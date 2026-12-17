import Cocoa
import FlutterMacOS
import PDFKit

/// 文件与图片：`dsh/files`、`dsh/media`。
///
/// Android 版走 SAF / MediaStore / content://；macOS 上引擎直接读写磁盘，所以这里
/// 「访客路径」就是真实路径，导出目标换成 Finder 里的 Downloads / Pictures。
///
/// 所有 PDF 解析、渲染与文件复制都在 `workQueue` 上串行执行，通道回调切回主线程；
/// PDF 文档按路径缓存（最多 4 份），`pdfClose` 只关闭对应文档或清空，并让尚未完成的
/// 旧页渲染结果作废（页码请求带代次）。渲染宽度限制在 4096px 以内。
final class MacFiles: NSObject {
  static let shared = MacFiles()

  private var files: FlutterMethodChannel?
  private var media: FlutterMethodChannel?

  /// Serial: PDFKit documents are not thread-safe across threads.
  private let workQueue = DispatchQueue(label: "dshgo.mac-files", qos: .userInitiated)

  private var pdfs: [String: PDFDocument] = [:]
  private var pdfOrder: [String] = []
  private var pdfEpoch = 0
  private static let maxCachedDocuments = 4
  private static let maxRenderWidth = 4096

  func attach(messenger: FlutterBinaryMessenger) {
    files = FlutterMethodChannel(name: "dsh/files", binaryMessenger: messenger)
    files?.setMethodCallHandler { [weak self] call, result in
      self?.handleFiles(call, result: result)
    }
    media = FlutterMethodChannel(name: "dsh/media", binaryMessenger: messenger)
    media?.setMethodCallHandler { [weak self] call, result in
      self?.handleMedia(call, result: result)
    }
  }

  private static var home: URL {
    FileManager.default.homeDirectoryForCurrentUser
  }

  private static var downloadsDir: URL {
    home.appendingPathComponent("Downloads/DSH-Go", isDirectory: true)
  }

  private static var picturesDir: URL {
    home.appendingPathComponent("Pictures/DSH Go", isDirectory: true)
  }

  /// Delivers a FlutterResult on the main thread.
  private func finish(_ result: @escaping FlutterResult, _ value: @autoclosure @escaping () -> Any?) {
    DispatchQueue.main.async { result(value()) }
  }

  private func finishError(_ result: @escaping FlutterResult, code: String, message: String?) {
    DispatchQueue.main.async { result(FlutterError(code: code, message: message, details: nil)) }
  }

  // MARK: - dsh/files

  private func handleFiles(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "resolveGuest":
      guard let path = args["path"] as? String, FileManager.default.fileExists(atPath: path) else {
        return result(nil)
      }
      result(path)
    case "listOutputs":
      result([[String: Any]]())
    case "open":
      guard let path = args["path"] as? String else { return result(nil) }
      let url = URL(fileURLWithPath: path)
      guard FileManager.default.fileExists(atPath: path) else {
        return result(FlutterError(code: "missing", message: "no such file", details: path))
      }
      NSWorkspace.shared.open(url)
      result(nil)
    case "saveToDownloads":
      guard let path = args["path"] as? String else { return result(nil) }
      let name = Self.safeName(args["name"] as? String ?? URL(fileURLWithPath: path).lastPathComponent)
      workQueue.async { [weak self] in
        guard let self else { return }
        do {
          let target = try self.copy(path: path, into: Self.downloadsDir, name: name)
          self.finish(result, "Downloads/DSH-Go/\(target.lastPathComponent)")
        } catch {
          self.finishError(result, code: "copy_failed", message: "\(error)")
        }
      }
    case "pdfInfo":
      guard let path = args["path"] as? String else { return result([[String: Any]]()) }
      workQueue.async { [weak self] in
        guard let self else { return }
        var pages: [[String: Any]] = []
        if let doc = self.document(path) {
          for index in 0..<doc.pageCount {
            guard let page = doc.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            pages.append(["width": Int(box.width), "height": Int(box.height)])
          }
        }
        self.finish(result, pages)
      }
    case "pdfPage":
      let path = args["path"] as? String
      let pageNumber = (args["page"] as? Int).map { $0 > 0 ? $0 - 1 : 0 } ?? 0
      let width = (args["width"] as? Int) ?? 1024
      let epoch = pdfEpoch
      workQueue.async { [weak self] in
        guard let self else { return }
        // Cancelled by a close while this page was queued.
        guard epoch == self.pdfEpoch, let path, let doc = self.document(path), let page = doc.page(at: pageNumber) else {
          self.finish(result, FlutterStandardTypedData(bytes: Data()))
          return
        }
        let png = self.render(page: page, width: width)
        if epoch != self.pdfEpoch {
          self.finish(result, FlutterStandardTypedData(bytes: Data()))
          return
        }
        self.finish(result, FlutterStandardTypedData(bytes: png ?? Data()))
      }
    case "pdfClose":
      let path = args["path"] as? String
      workQueue.async { [weak self] in
        guard let self else { return }
        if let path, !path.isEmpty {
          self.pdfs.removeValue(forKey: path)
          self.pdfOrder.removeAll { $0 == path }
        } else {
          self.pdfs.removeAll()
          self.pdfOrder.removeAll()
        }
        self.pdfEpoch &+= 1
        DispatchQueue.main.async { result(nil) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Must be called on [workQueue].
  private func document(_ path: String) -> PDFDocument? {
    if let cached = pdfs[path] {
      if let index = pdfOrder.firstIndex(of: path) {
        pdfOrder.remove(at: index)
        pdfOrder.append(path)
      }
      return cached
    }
    guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
    pdfs[path] = doc
    pdfOrder.append(path)
    while pdfOrder.count > Self.maxCachedDocuments {
      let oldest = pdfOrder.removeFirst()
      pdfs.removeValue(forKey: oldest)
    }
    return doc
  }

  /// Renders with a bitmap CGContext (safe off the main thread) and caps the
  /// target width so huge PDF pages cannot allocate unbounded bitmaps.
  private func render(page: PDFPage, width: Int) -> Data? {
    let box = page.bounds(for: .mediaBox)
    guard box.width > 0, box.height > 0 else { return nil }
    let clampedWidth = max(64, min(width, Self.maxRenderWidth))
    let scale = CGFloat(clampedWidth) / box.width
    let pixelWidth = clampedWidth
    let pixelHeight = max(1, min(16_384, Int((box.height * scale).rounded())))
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil,
        width: pixelWidth,
        height: pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    context.scaleBy(x: scale, y: scale)
    page.draw(with: .mediaBox, to: context)
    guard let image = context.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])
  }

  // MARK: - dsh/media

  private func handleMedia(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "saveImage":
      guard let data = args["bytes"] as? FlutterStandardTypedData else {
        return result(FlutterError(code: "no_bytes", message: nil, details: nil))
      }
      let name = Self.safeName(args["name"] as? String ?? "image.png")
      let bytes = data.data
      workQueue.async { [weak self] in
        guard let self else { return }
        let dir = Self.picturesDir
        do {
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          let target = Self.unique(dir.appendingPathComponent(name))
          try bytes.write(to: target)
          self.finish(result, "Pictures/DSH Go/\(target.lastPathComponent)")
        } catch {
          self.finishError(result, code: "failed", message: "\(error)")
        }
      }
    case "openSettings":
      // 没有相册权限这一步；打开「隐私与安全性」让需要的权限可达。
      if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
        NSWorkspace.shared.open(url)
        result(true)
      } else {
        result(false)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 工具

  private func copy(path: String, into dir: URL, name: String) throws -> URL {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = Self.unique(dir.appendingPathComponent(name))
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target)
    return target
  }

  private static func unique(_ url: URL) -> URL {
    guard FileManager.default.fileExists(atPath: url.path) else { return url }
    let base = url.deletingPathExtension().lastPathComponent
    let ext = url.pathExtension
    for index in 2...999 {
      let candidate = url.deletingLastPathComponent()
        .appendingPathComponent(ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)")
      if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return url
  }

  private static func safeName(_ raw: String) -> String {
    let cleaned = raw
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "\u{0}", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "dsh-file" : String(cleaned.prefix(120))
  }
}

import Cocoa
import FlutterMacOS
import ServiceManagement

/// `dsh/desktop`：桌面 runner 通道在 macOS 上的实现（拖放文件/文件夹、剪贴板附件、登录项、
/// 自更新替换）。协议与上游 DesktopChannel.swift 一致，但挂在现有 MacHost 窗口上，
/// 不依赖 window_manager / webview_flutter 插件。
final class MacDesktopChannel {
  static let shared = MacDesktopChannel()

  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?

  /// 当前页面接受文件拖放（对话输入区可见且可用时由 Dart 打开）。
  private var takesDrops = false
  private var hovering = false

  func attach(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    let channel = FlutterMethodChannel(name: "dsh/desktop", binaryMessenger: messenger)
    self.channel = channel
    window.registerForDraggedTypes([.fileURL])
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "openedAtLogin":
      guard let app = NSApp.delegate as? AppDelegate else { return result(false) }
      app.whenLaunched { result($0) }
    case "getAutoStart":
      result(Self.autoStartEnabled)
    case "setAutoStart":
      result(Self.setAutoStart(args["enabled"] as? Bool == true))
    case "hasClipboardAttachment":
      result(DesktopFiles.clipboardHasAttachment())
    case "readClipboardAttachment":
      DesktopFiles.readClipboard(maxImageBytes: args["maxImageBytes"] as? Int ?? .max) { result($0) }
    case "setDropEnabled":
      takesDrops = call.arguments as? Bool == true
      if !takesDrops { dragLeft() }
      result(true)
    case "titleDoubleClicked":
      titleDoubleClicked()
      result(nil)
    case "replaceApp":
      replaceApp(with: args["path"] as? String ?? "", result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: 登录项

  private static var autoStartEnabled: Bool {
    if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
    return false
  }

  /// 登录项需要 macOS 13+（部署目标 12.0 上返回 false，由界面提示系统版本）。
  private static func setAutoStart(_ on: Bool) -> Bool {
    guard #available(macOS 13.0, *) else { return false }
    let item = SMAppService.mainApp
    do {
      if on {
        if item.status != .enabled && item.status != .requiresApproval { try item.register() }
        if item.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        return item.status == .enabled
      }
      if item.status != .notRegistered { try item.unregister() }
      return true
    } catch {
      NSLog("Login item: %@", error.localizedDescription)
      return false
    }
  }

  /// 系统设置 › 桌面与程序坞 ›「双击窗口标题栏以」。
  private func titleDoubleClicked() {
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "None": break
    case "Minimize": window?.performMiniaturize(nil)
    default: window?.performZoom(nil)
    }
  }

  /// 自更新：把新版本放到当前 App 的位置；正在运行的进程继续用已加载的文件直到退出。
  private func replaceApp(with path: String, _ result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: URL(fileURLWithPath: path))
        DispatchQueue.main.async { result(true) }
      } catch {
        let failure = FlutterError(code: "replace_failed", message: error.localizedDescription, details: nil)
        DispatchQueue.main.async { result(failure) }
      }
    }
  }

  // MARK: 拖放

  func dragEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
    let files = DesktopFiles.paths(on: drag.draggingPasteboard)
    guard takesDrops, !files.isEmpty else { return [] }
    hovering = true
    channel?.invokeMethod("onDropHover", arguments: ["active": true, "count": files.count])
    return .copy
  }

  func dragUpdated() -> NSDragOperation {
    hovering ? .copy : []
  }

  func dragLeft() {
    guard hovering else { return }
    hovering = false
    channel?.invokeMethod("onDropHover", arguments: ["active": false, "count": 0])
  }

  func dropped(_ drag: any NSDraggingInfo) -> Bool {
    guard hovering else { return false }
    let files = DesktopFiles.paths(on: drag.draggingPasteboard)
    dragLeft()
    guard !files.isEmpty else { return false }
    channel?.invokeMethod("onDropFiles", arguments: files)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    return true
  }
}

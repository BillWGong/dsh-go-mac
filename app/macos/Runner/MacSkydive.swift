import AVFoundation
import Cocoa
import FlutterMacOS
import ScreenCaptureKit
import Security

/// Skydive for Mac: the macOS platform layer behind `dsh/phone/skydive`.
///
/// What this layer really does, on explicit user action only:
///   - reports screen-recording and microphone permission state and asks macOS
///     for them through the normal system prompts;
///   - lists displays and windows with ScreenCaptureKit and captures a single
///     frame for preview (hardware path, no Dart frame copies);
///   - measures the microphone input level with AVAudioEngine and releases it;
///   - shows the native floating control panel (Live Island) and the click-through
///     annotation overlay, which is excluded from capture (`sharingType = .none`)
///     so guidance drawings can never be fed back into a shared picture.
///
/// What it deliberately does not do: `startSession` never fabricates a live
/// session. Upstream Skydive drives a realtime model service that has no usable
/// third-party authorization for this macOS client, so the call fails with
/// `skydive_service_unavailable` and the UI keeps that entry off.
final class MacSkydive: NSObject {
  static let shared = MacSkydive()

  private var methods: FlutterMethodChannel?
  private var events: FlutterEventChannel?
  private var sink: FlutterEventSink?
  private var island: LiveIslandPanel?
  private var overlay: AnnotationOverlayWindow?
  private var micEngine: AVAudioEngine?

  func attach(messenger: FlutterBinaryMessenger) {
    methods = FlutterMethodChannel(name: "dsh/phone/skydive", binaryMessenger: messenger)
    methods?.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    events = FlutterEventChannel(name: "dsh/phone/skydive/events", binaryMessenger: messenger)
    events?.setStreamHandler(EventBridge(
      onListen: { [weak self] sink in self?.sink = sink },
      onCancel: { [weak self] in self?.sink = nil }
    ))
    // Returning from System Settings: re-check permission as soon as the app is
    // active again, and re-list targets when displays are plugged or removed.
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(appDidBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(screensDidChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  @objc private func appDidBecomeActive() {
    emit(["type": "appActive"])
  }

  @objc private func screensDidChange() {
    emit(["type": "screensChanged"])
  }

  private func emit(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.sink?(payload)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "status", "getStatus":
      result(statusPayload())
    case "requestScreenPermission", "requestScreenCapturePermission":
      if #available(macOS 10.15, *) {
        if CGPreflightScreenCaptureAccess() {
          result(["granted": true, "status": "granted", "alreadyGranted": true])
          return
        }
        // Asks macOS to show the screen-recording prompt when the app is
        // eligible. Returns right away; the user answers in the system UI and
        // the Dart side re-checks on activation with bounded retries.
        let started = Date()
        let ok = CGRequestScreenCaptureAccess()
        let granted = ok || CGPreflightScreenCaptureAccess()
        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        result([
          "granted": granted,
          "status": granted ? "granted" : "denied",
          "alreadyGranted": false,
          "elapsedMs": elapsedMs,
          "promptLikelyShown": !granted && elapsedMs < 400,
        ])
      } else {
        result(["granted": false, "status": "unavailable"])
      }
    case "probeScreenCapture":
      probeScreenCapture(result: result)
    case "relaunchApp":
      relaunchApp(result: result)
    case "requestMicrophonePermission", "requestMicPermission":
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized:
        result(["granted": true, "status": "authorized"])
      case .denied, .restricted:
        result(["granted": false, "status": "denied"])
      case .notDetermined:
        AVCaptureDevice.requestAccess(for: .audio) { granted in
          DispatchQueue.main.async {
            result(["granted": granted, "status": granted ? "authorized" : "denied"])
          }
        }
      @unknown default:
        result(["granted": false, "status": "denied"])
      }
    case "listCaptureTargets":
      listCaptureTargets(result: result)
    case "captureSnapshot":
      captureSnapshot(args, result: result)
    case "deleteSnapshot":
      deleteSnapshot(args, result: result)
    case "measureMicLevel", "micLevel":
      measureMicLevel(result: result)
    case "startSession":
      // Honest degradation: no service authorization for a third-party macOS
      // client, so a live Skydive session is not started or simulated.
      result(
        FlutterError(
          code: "skydive_service_unavailable",
          message: "Skydive realtime sessions are unavailable on this macOS build (no service authorization).",
          details: ["platform": "macos", "cloudAvailable": false]
        )
      )
    case "stopSession", "endSession":
      stopAll()
      emit(["type": "stopped", "reason": "user"])
      result(true)
    case "pauseSession":
      emit(["type": "pause"])
      result(true)
    case "resumeSession":
      emit(["type": "resume"])
      result(true)
    case "showIsland":
      showIsland(args)
      result(true)
    case "hideIsland":
      hideIsland()
      result(true)
    case "showAnnotation", "showAnnotations":
      showAnnotation(args, result: result)
    case "clearAnnotation", "clearAnnotations":
      clearAnnotation()
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func statusPayload() -> [String: Any] {
    let micStatus: String
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: micStatus = "authorized"
    case .denied: micStatus = "denied"
    case .restricted: micStatus = "restricted"
    case .notDetermined: micStatus = "notDetermined"
    @unknown default: micStatus = "denied"
    }
    let screenGranted = CGPreflightScreenCaptureAccess()
    let info = Bundle.main.infoDictionary ?? [:]
    return [
      "platform": "macos",
      "ready": false,
      "active": false,
      "phase": "unavailable",
      "cloudAvailable": false,
      "reason": "skydive_service_unavailable",
      "screenPermission": screenGranted ? "granted" : "denied",
      "microphonePermission": micStatus,
      "screenCaptureKit": ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 12, minorVersion: 3, patchVersion: 0)),
      "bundleId": Bundle.main.bundleIdentifier ?? "",
      "appPath": Bundle.main.bundlePath,
      "cdhash": Self.codeDirectoryHash(),
      "version": "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))",
      "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
    ]
  }

  /// cdhash of the running bundle: TCC matches ad-hoc signed builds by this
  /// value, so it is the identity a permission grant is tied to.
  private static func codeDirectoryHash() -> String {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
          let code else { return "" }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any],
          let unique = dict[kSecCodeInfoUnique as String] as? Data else { return "" }
    return unique.map { String(format: "%02x", $0) }.joined()
  }

  /// Real ScreenCaptureKit availability probe: distinguishes "TCC declined",
  /// "capture service error" and "works" instead of trusting a single preflight.
  private func probeScreenCapture(result: @escaping FlutterResult) {
    guard #available(macOS 12.3, *) else {
      result([
        "ok": false,
        "supported": false,
        "preflight": CGPreflightScreenCaptureAccess(),
        "errorDomain": "os",
        "errorCode": 0,
        "errorMessage": "ScreenCaptureKit needs macOS 12.3 or later",
      ])
      return
    }
    var finished = false
    let finish: ([String: Any]) -> Void = { payload in
      DispatchQueue.main.async {
        if finished { return }
        finished = true
        result(payload)
      }
    }
    Task { @MainActor in
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        finish([
          "ok": true,
          "supported": true,
          "preflight": CGPreflightScreenCaptureAccess(),
          "displayCount": content.displays.count,
          "windowCount": content.windows.count,
        ])
      } catch {
        let ns = error as NSError
        finish([
          "ok": false,
          "supported": true,
          "preflight": CGPreflightScreenCaptureAccess(),
          "errorDomain": ns.domain,
          "errorCode": ns.code,
          "errorMessage": ns.localizedDescription,
        ])
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
      finish([
        "ok": false,
        "supported": true,
        "preflight": CGPreflightScreenCaptureAccess(),
        "errorDomain": "timeout",
        "errorCode": -1,
        "errorMessage": "ScreenCaptureKit probe timed out",
      ])
    }
  }

  /// Relaunches the app through LaunchServices (used after a permission grant
  /// that macOS only applies to a fresh process).
  private func relaunchApp(result: @escaping FlutterResult) {
    let url = Bundle.main.bundleURL
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
      DispatchQueue.main.async {
        if let error {
          result(FlutterError(code: "relaunch_failed", message: error.localizedDescription, details: nil))
          return
        }
        result(true)
        NSApp.terminate(nil)
      }
    }
  }

  // MARK: - Capture targets (ScreenCaptureKit)

  private func listCaptureTargets(result: @escaping FlutterResult) {
    guard #available(macOS 12.3, *) else {
      result(FlutterError(code: "unsupported_os", message: "ScreenCaptureKit needs macOS 12.3 or later.", details: nil))
      return
    }
    Task { @MainActor in
      if #available(macOS 12.3, *) {
        self.listCaptureTargets12(result: result)
      } else {
        result(FlutterError(code: "unsupported_os", message: "ScreenCaptureKit needs macOS 12.3 or later.", details: nil))
      }
    }
  }

  @available(macOS 12.3, *)
  @MainActor
  private func listCaptureTargets12(result: @escaping FlutterResult) {
    var finished = false
    let finish: (Any) -> Void = { value in
      DispatchQueue.main.async {
        if finished { return }
        finished = true
        result(value)
      }
    }
    Task { @MainActor in
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPid = ProcessInfo.processInfo.processIdentifier
        var displays: [[String: Any]] = []
        for display in content.displays {
          let bounds = CGDisplayBounds(display.displayID)
          displays.append([
            "id": String(display.displayID),
            "name": "Display \(display.displayID)",
            "x": bounds.origin.x,
            "y": bounds.origin.y,
            "width": bounds.width,
            "height": bounds.height,
            "scale": NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
          })?.backingScaleFactor ?? 1.0,
          ])
        }
        var windows: [[String: Any]] = []
        for window in content.windows {
          if window.owningApplication?.processID == ownPid { continue }
          if window.frame.width < 120 || window.frame.height < 80 { continue }
          let title = window.title ?? ""
          let app = window.owningApplication?.applicationName ?? ""
          if title.isEmpty && app.isEmpty { continue }
          windows.append([
            "id": String(window.windowID),
            "title": title,
            "app": app,
            "x": window.frame.origin.x,
            "y": window.frame.origin.y,
            "width": window.frame.width,
            "height": window.frame.height,
            "scale": 1.0,
          ])
          if windows.count >= 40 { break }
        }
        finish(["displays": displays, "windows": windows])
      } catch {
        let ns = error as NSError
        let denied = Self.isScreenCaptureDenied(error: ns)
        finish(FlutterError(
          code: denied ? "screen_permission_required" : "capture_list_failed",
          message: ns.localizedDescription,
          details: [
            "domain": ns.domain,
            "code": ns.code,
            "preflight": CGPreflightScreenCaptureAccess(),
          ]
        ))
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
      finish(FlutterError(
        code: "capture_list_timeout",
        message: "ScreenCaptureKit did not answer in time.",
        details: ["domain": "timeout", "code": -1, "preflight": CGPreflightScreenCaptureAccess()]
      ))
    }
  }

  /// Maps a ScreenCaptureKit error to "permission declined" only when the
  /// system actually says so; other failures stay capture-service errors.
  private static func isScreenCaptureDenied(error: NSError) -> Bool {
    // Literal domain: the SCStreamErrorDomain constant needs macOS 12.3 while
    // this app still supports macOS 12.0.
    if error.domain == "SCStreamErrorDomain" && error.code == -3801 { return true }
    if error.domain == NSCocoaErrorDomain && error.code == 257 { return true }
    return false
  }

  private func captureSnapshot(_ args: [String: Any], result: @escaping FlutterResult) {
    guard #available(macOS 14.0, *) else {
      result(FlutterError(code: "unsupported_os", message: "Single-frame preview needs macOS 14 or later.", details: nil))
      return
    }
    let kind = args["kind"] as? String ?? "display"
    let id = args["id"] as? String ?? ""
    Task { @MainActor in
      if #available(macOS 14.0, *) {
        await self.captureSnapshot14(kind: kind, id: id, result: result)
      } else {
        result(FlutterError(code: "unsupported_os", message: "Single-frame preview needs macOS 14 or later.", details: nil))
      }
    }
  }

  @available(macOS 14.0, *)
  @MainActor
  private func captureSnapshot14(kind: String, id: String, result: @escaping FlutterResult) async {
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let width: Int
        let height: Int
        if kind == "window", let window = content.windows.first(where: { String($0.windowID) == id }) {
          filter = SCContentFilter(desktopIndependentWindow: window)
          width = max(1, Int(window.frame.width))
          height = max(1, Int(window.frame.height))
        } else if let display = content.displays.first(where: { String($0.displayID) == id }) ?? content.displays.first {
          filter = SCContentFilter(display: display, excludingWindows: [])
          width = max(1, Int(display.width))
          height = max(1, Int(display.height))
        } else {
          result(FlutterError(code: "capture_target_missing", message: "The selected screen or window is gone.", details: nil))
          return
        }
        let config = SCStreamConfiguration()
        config.width = min(width, 3840)
        config.height = min(height, 2160)
        config.showsCursor = true
        config.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else {
          result(FlutterError(code: "capture_failed", message: "Could not encode the frame.", details: nil))
          return
        }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("skydive-snapshot-\(UUID().uuidString).png")
        try png.write(to: path, options: .atomic)
        result(["path": path.path, "width": image.width, "height": image.height, "bytes": png.count])
      } catch {
        let ns = error as NSError
        result(FlutterError(
          code: Self.isScreenCaptureDenied(error: ns) ? "screen_permission_required" : "capture_failed",
          message: ns.localizedDescription,
          details: ["domain": ns.domain, "code": ns.code, "preflight": CGPreflightScreenCaptureAccess()]
        ))
      }
  }

  private func deleteSnapshot(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let path = args["path"] as? String else {
      result(false)
      return
    }
    // Only files this plugin wrote to the temporary directory may be removed.
    let url = URL(fileURLWithPath: path)
    let temp = FileManager.default.temporaryDirectory.standardizedFileURL
    if url.standardizedFileURL.deletingLastPathComponent().path == temp.path,
       url.lastPathComponent.hasPrefix("skydive-snapshot-") {
      try? FileManager.default.removeItem(at: url)
    }
    result(true)
  }

  // MARK: - Microphone level (no recording kept)

  private func measureMicLevel(result: @escaping FlutterResult) {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      result(FlutterError(code: "microphone_permission_required", message: "Microphone permission is required.", details: nil))
      return
    }
    stopMic()
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.inputFormat(forBus: 0)
    if format.sampleRate <= 0 || format.channelCount == 0 {
      result(["level": 0.0, "measured": false])
      return
    }
    micEngine = engine
    var finished = false
    let finish: (Double, Bool) -> Void = { [weak self] level, measured in
      DispatchQueue.main.async {
        if finished { return }
        finished = true
        self?.stopMic()
        result(["level": level, "measured": measured])
      }
    }
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      guard let data = buffer.floatChannelData?[0] else { return }
      let frames = Int(buffer.frameLength)
      if frames == 0 { return }
      var sum: Float = 0
      for i in 0..<frames { sum += data[i] * data[i] }
      let rms = sqrt(sum / Float(frames))
      finish(Double(rms), true)
    }
    do {
      try engine.start()
    } catch {
      stopMic()
      result(FlutterError(code: "microphone_failed", message: "The microphone could not start.", details: nil))
      return
    }
    // Never leave the engine running if no buffer arrives.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { finish(0, false) }
  }

  private func stopMic() {
    if let engine = micEngine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      micEngine = nil
    }
  }

  // MARK: - Live Island (native floating controls)

  private func showIsland(_ args: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      let panel = self?.island ?? LiveIslandPanel()
      panel.onPause = { [weak self] in self?.emit(["type": "pause"]) }
      panel.onStop = { [weak self] in self?.emit(["type": "stop"]) }
      panel.update(
        status: args["status"] as? String ?? "待命",
        scope: args["scope"] as? String ?? "未共享",
        microphone: args["microphone"] as? String ?? "麦克风关",
        paused: args["paused"] as? Bool ?? false
      )
      panel.showOnFrontScreen()
      self?.island = panel
    }
  }

  private func hideIsland() {
    DispatchQueue.main.async { [weak self] in
      self?.island?.orderOut(nil)
      self?.island = nil
    }
  }

  // MARK: - Annotation overlay (click-through, never captured)

  private func showAnnotation(_ args: [String: Any], result: @escaping FlutterResult) {
    guard #available(macOS 12.3, *) else {
      result(FlutterError(code: "unsupported_os", message: "ScreenCaptureKit needs macOS 12.3 or later.", details: nil))
      return
    }
    let kind = args["kind"] as? String ?? "display"
    let id = args["id"] as? String ?? ""
    let items = args["items"] as? [[String: Any]] ?? []
    let durationMs = max(1000, min(15000, args["durationMs"] as? Int ?? 4000))
    let paused = args["paused"] as? Bool ?? false
    Task { @MainActor in
      if #available(macOS 12.3, *) {
        await self.showAnnotation12(kind: kind, id: id, items: items, durationMs: durationMs, paused: paused, result: result)
      } else {
        result(FlutterError(code: "unsupported_os", message: "ScreenCaptureKit needs macOS 12.3 or later.", details: nil))
      }
    }
  }

  @available(macOS 12.3, *)
  @MainActor
  private func showAnnotation12(kind: String, id: String, items: [[String: Any]], durationMs: Int, paused: Bool, result: @escaping FlutterResult) async {
      var quartzFrame: CGRect?
      if kind == "display" {
        // The overlay is an ordinary window and does not need screen-recording
        // permission; display bounds come from CoreGraphics directly.
        if let displayId = UInt32(id) {
          let bounds = CGDisplayBounds(displayId)
          if bounds.width > 0 && bounds.height > 0 { quartzFrame = bounds }
        }
        if quartzFrame == nil, let screen = NSScreen.main {
          quartzFrame = quartzToQuartz(screen.frame)
        }
      } else {
        do {
          let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
          if let window = content.windows.first(where: { String($0.windowID) == id }) {
            quartzFrame = window.frame
          }
        } catch {}
      }
      guard let frame = quartzFrame else {
        result(FlutterError(code: "annotation_target_missing", message: "The selected screen or window is gone.", details: nil))
        return
      }
      self.clearAnnotation()
      let window = AnnotationOverlayWindow(frame: self.appKitRect(fromQuartz: frame), items: items)
      window.orderFrontRegardless()
      self.overlay = window
      if !paused {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(durationMs)) { [weak self] in
          if self?.overlay === window {
            self?.clearAnnotation()
            self?.emit(["type": "annotationDismissed"])
          }
        }
      }
      result(true)
  }

  private func clearAnnotation() {
    DispatchQueue.main.async { [weak self] in
      self?.overlay?.orderOut(nil)
      self?.overlay = nil
    }
  }

  private func stopAll() {
    stopMic()
    clearAnnotation()
    hideIsland()
  }

  // MARK: - Coordinate conversion

  private func primaryHeight() -> CGFloat {
    return NSScreen.screens.first?.frame.height ?? 0
  }

  /// Quartz screen coordinates (origin top-left of the primary display) to
  /// AppKit global coordinates (origin bottom-left of the primary display).
  private func appKitRect(fromQuartz rect: CGRect) -> CGRect {
    let h = primaryHeight()
    return CGRect(x: rect.origin.x, y: h - rect.origin.y - rect.height, width: rect.width, height: rect.height)
  }

  private func quartzToQuartz(_ rect: CGRect) -> CGRect {
    let h = primaryHeight()
    return CGRect(x: rect.origin.x, y: h - rect.origin.y - rect.height, width: rect.width, height: rect.height)
  }
}

private final class EventBridge: NSObject, FlutterStreamHandler {
  let onListenCallback: (FlutterEventSink?) -> Void
  let onCancelCallback: () -> Void

  init(onListen: @escaping (FlutterEventSink?) -> Void, onCancel: @escaping () -> Void) {
    onListenCallback = onListen
    onCancelCallback = onCancel
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    onListenCallback(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    onCancelCallback()
    return nil
  }
}

/// Native floating control panel: drag anywhere on its background, stays on all
/// spaces, never activates the app, and only the person's clicks pause/stop.
private final class LiveIslandPanel: NSPanel {
  var onPause: (() -> Void)?
  var onStop: (() -> Void)?
  private let titleLabel = NSTextField(labelWithString: "Skydive")
  private let detailLabel = NSTextField(labelWithString: "")
  private let pauseButton = NSButton(title: "暂停", target: nil, action: nil)
  private let stopButton = NSButton(title: "停止", target: nil, action: nil)

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 330, height: 66),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    level = .popUpMenu
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
    isReleasedWhenClosed = false
    // Never let the island appear in the captured picture.
    sharingType = .none

    let dragView = IslandDragView(frame: NSRect(x: 0, y: 0, width: 330, height: 66))
    dragView.wantsLayer = true
    dragView.layer?.cornerRadius = 18
    dragView.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
    dragView.layer?.borderWidth = 1
    dragView.layer?.borderColor = NSColor.separatorColor.cgColor
    dragView.autoresizingMask = [.width, .height]

    titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    detailLabel.font = NSFont.systemFont(ofSize: 11)
    detailLabel.textColor = .secondaryLabelColor
    detailLabel.lineBreakMode = .byTruncatingTail

    pauseButton.bezelStyle = .rounded
    pauseButton.target = self
    pauseButton.action = #selector(pauseTapped)
    pauseButton.controlSize = .small
    stopButton.bezelStyle = .rounded
    stopButton.target = self
    stopButton.action = #selector(stopTapped)
    stopButton.controlSize = .small
    stopButton.contentTintColor = .systemRed

    let textStack = NSStackView(views: [titleLabel, detailLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2
    let row = NSStackView(views: [textStack, pauseButton, stopButton])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false
    dragView.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: dragView.leadingAnchor, constant: 14),
      row.trailingAnchor.constraint(equalTo: dragView.trailingAnchor, constant: -10),
      row.centerYAnchor.constraint(equalTo: dragView.centerYAnchor),
      titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170),
      detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170),
    ])
    contentView = dragView
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func update(status: String, scope: String, microphone: String, paused: Bool) {
    titleLabel.stringValue = "Skydive · \(status)"
    detailLabel.stringValue = "\(scope) · \(microphone)"
    pauseButton.title = paused ? "恢复" : "暂停"
  }

  func showOnFrontScreen() {
    guard let screen = NSScreen.main ?? NSScreen.screens.first else {
      orderFrontRegardless()
      return
    }
    let visible = screen.visibleFrame
    // Bottom-center above the Dock, clear of the menu bar and most work areas.
    if frame.origin == .zero {
      let x = visible.midX - frame.width / 2
      let y = visible.minY + 24
      setFrameOrigin(NSPoint(x: min(max(x, visible.minX + 12), visible.maxX - frame.width - 12), y: y))
    } else {
      // Keep a dragged island on a visible screen (monitor unplugged).
      let center = NSPoint(x: frame.midX, y: frame.midY)
      if !NSScreen.screens.contains(where: { $0.visibleFrame.contains(center) }) {
        let x = visible.midX - frame.width / 2
        setFrameOrigin(NSPoint(x: x, y: visible.minY + 24))
      }
    }
    orderFrontRegardless()
  }

  @objc private func pauseTapped() { onPause?() }
  @objc private func stopTapped() { onStop?() }
}

private final class IslandDragView: NSView {
  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }
}

/// Transparent, click-through annotation layer. `sharingType = .none` keeps it
/// out of every ScreenCaptureKit capture, so drawn guidance never recurses.
private final class AnnotationOverlayWindow: NSWindow {
  init(frame: NSRect, items: [[String: Any]]) {
    super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    sharingType = .none
    let view = AnnotationView(frame: NSRect(origin: .zero, size: frame.size), items: items)
    contentView = view
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private final class AnnotationView: NSView {
  private let items: [[String: Any]]

  init(frame: NSRect, items: [[String: Any]]) {
    self.items = items
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let accent = NSColor.systemYellow.withAlphaComponent(0.95).cgColor
    let stroke = NSColor.black.withAlphaComponent(0.7).cgColor
    for item in items {
      let kind = item["kind"] as? String ?? "rect"
      let x = CGFloat((item["x"] as? NSNumber)?.doubleValue ?? 0) * bounds.width
      let y = CGFloat((item["y"] as? NSNumber)?.doubleValue ?? 0) * bounds.height
      let w = CGFloat((item["w"] as? NSNumber)?.doubleValue ?? 0) * bounds.width
      let h = CGFloat((item["h"] as? NSNumber)?.doubleValue ?? 0) * bounds.height
      // Normalized coordinates use a top-left origin inside the shared frame.
      let rect = NSRect(x: x, y: bounds.height - y - h, width: w, height: h)
      switch kind {
      case "circle", "ellipse":
        let path = CGPath(ellipseIn: rect, transform: nil)
        ctx.setLineWidth(4)
        ctx.setStrokeColor(stroke)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineWidth(2.5)
        ctx.setStrokeColor(accent)
        ctx.addPath(path)
        ctx.strokePath()
      case "arrow", "line":
        ctx.setLineWidth(3)
        ctx.setStrokeColor(stroke)
        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.strokePath()
        ctx.setStrokeColor(accent)
        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.strokePath()
      case "text":
        let text = item["text"] as? String ?? ""
        let font = NSFont.systemFont(ofSize: 18, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: NSColor.white,
          .backgroundColor: NSColor.black.withAlphaComponent(0.65),
        ]
        (text as NSString).draw(at: NSPoint(x: rect.minX, y: rect.minY), withAttributes: attrs)
      case "polyline":
        let points = item["points"] as? [[NSNumber]] ?? []
        guard points.count >= 2 else { break }
        let path = CGMutablePath()
        for (index, pair) in points.enumerated() {
          guard pair.count >= 2 else { continue }
          let px = CGFloat(pair[0].doubleValue) * bounds.width
          let py = bounds.height - CGFloat(pair[1].doubleValue) * bounds.height
          if index == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(6)
        ctx.setStrokeColor(stroke)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineWidth(3.5)
        ctx.setStrokeColor(accent)
        ctx.addPath(path)
        ctx.strokePath()
      default:
        let path = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setLineWidth(4)
        ctx.setStrokeColor(stroke)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineWidth(2.5)
        ctx.setStrokeColor(accent)
        ctx.addPath(path)
        ctx.strokePath()
      }
    }
  }
}

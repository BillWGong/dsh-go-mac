import Cocoa
import Carbon
import FlutterMacOS
import QuartzCore

/// 窗口版式：自适应 Mac 布局，或手机竖屏。
enum MacWindowMode: String {
  case adaptive
  case phone
}

/// macOS 平台层的主入口：窗口、菜单、深链，以及几个轻量通道。
///
/// 原版里这些由 Kotlin 提供（`dsh/app`、`dsh/links`、`dsh/shortcuts` …）。Mac 上没有
/// Android 的 Activity/Intent，于是这里换成 NSWindow / NSMenu / NSAppleEvent。
final class MacHost: NSObject {
  static let shared = MacHost()

  /// Build-time Skydive switch. v2.4.0 ships with Skydive off (`DSHSkydiveEnabled`
  /// is false in Info.plist): the native channels, the observers and the app-menu
  /// entry are not installed, so nothing can prompt for screen/mic access or
  /// start a capture. A debug run can opt in with `DSH_SKYDIVE_ENABLED=1`.
  static let skydiveEnabled: Bool = {
    if ProcessInfo.processInfo.environment["DSH_SKYDIVE_ENABLED"] == "1" { return true }
    return (Bundle.main.object(forInfoDictionaryKey: "DSHSkydiveEnabled") as? Bool) ?? false
  }()

  private static let modeKey = "dsh.windowMode"

  private weak var window: NSWindow?
  private var windowChannel: FlutterMethodChannel?
  private var windowEvents: FlutterEventChannel?
  private var linkChannel: FlutterMethodChannel?
  private var eventSink: FlutterEventSink?

  private var pendingLinks: [String] = []
  private var linksReady = false

  private(set) var mode: MacWindowMode = .adaptive
  private var adaptiveFrame: NSRect?
  private var phoneMenuItem: NSMenuItem?

  // MARK: - 生命周期

  /// 由 MainFlutterWindow 在创建 FlutterViewController 之后调用。
  func attach(window: NSWindow, controller: FlutterViewController) {
    self.window = window
    let messenger = controller.engine.binaryMessenger

    let appChannel = FlutterMethodChannel(name: "dsh/app", binaryMessenger: messenger)
    appChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleApp(call, result: result)
    }

    window.isMovableByWindowBackground = false
    applyChrome(for: mode)
    windowChannel = FlutterMethodChannel(name: "dsh/window", binaryMessenger: messenger)
    windowChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleWindow(call, result: result)
    }
    windowEvents = FlutterEventChannel(name: "dsh/window/events", binaryMessenger: messenger)
    windowEvents?.setStreamHandler(WindowStreamHandler(host: self))

    linkChannel = FlutterMethodChannel(name: "dsh/links", binaryMessenger: messenger)
    linkChannel?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "ready":
        self.linksReady = true
        let held = self.pendingLinks
        self.pendingLinks.removeAll()
        result(true)
        for uri in held { self.deliver(uri: uri) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    MacNotify.shared.attach(messenger: messenger)
    MacFiles.shared.attach(messenger: messenger)
    // `dsh/desktop`：拖放文件、剪贴板附件、登录项、自更新替换（Dart 侧 lib/desktop/runner_channel.dart）。
    MacDesktopChannel.shared.attach(window: window, messenger: messenger)
    MacPerformance.shared.attach(messenger: messenger)
    MacVoice.shared.attach(messenger: messenger)
    MacPetOverlay.shared.attach(messenger: messenger)
    if Self.skydiveEnabled { MacSkydive.shared.attach(messenger: messenger) }
    // 状态栏胶囊 + 全局快捷键 ⌥Space：必须挂上，否则 Dart 侧 `dsh/menubar` 静默失效。
    MacMenuBar.shared.attach(messenger: messenger)
    MacStubs.attach(messenger: messenger)

    mode = MacWindowMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .adaptive
    // Window chrome geometry (traffic lights) reaches Flutter on every layout
    // change, so pages never draw under the native buttons.
    let center = NotificationCenter.default
    for name in [
      NSWindow.didResizeNotification,
      NSWindow.didEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification,
      NSWindow.didChangeScreenNotification,
      NSWindow.didMoveNotification,
    ] {
      center.addObserver(self, selector: #selector(windowLayoutChanged(_:)), name: name, object: window)
    }
    DispatchQueue.main.async { [weak self] in
      self?.applyMode(self?.mode ?? .adaptive, persist: false)
      self?.emitChrome()
    }
  }

  @objc private func windowLayoutChanged(_ notification: Notification) {
    emitChrome()
  }

  /// Geometry the Flutter side needs to keep content clear of the native
  /// window buttons: top/left insets in points, full-screen and phone state.
  func chromeMetrics() -> [String: Any] {
    guard let window else {
      return ["type": "chrome", "topInset": 0.0, "leftInset": 0.0, "fullScreen": false, "phone": false]
    }
    let fullScreen = window.styleMask.contains(.fullScreen)
    let phone = mode == .phone
    let windowHeight = window.frame.height
    var union = NSRect.null
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      guard let button = window.standardWindowButton(kind), let superview = button.superview else { continue }
      let rect = superview.convert(button.frame, to: nil)
      union = union.union(rect)
    }
    var topInset: Double = 0
    var leftInset: Double = 0
    if !fullScreen && !phone && !union.isNull && windowHeight > 0 {
      // Buttons are reported in bottom-left window coordinates.
      let bottomFromTop = windowHeight - union.minY
      topInset = Double(max(0, bottomFromTop + 6))
      leftInset = Double(max(0, union.maxX + 6))
    }
    return [
      "type": "chrome",
      "topInset": topInset,
      "leftInset": leftInset,
      "fullScreen": fullScreen,
      "phone": phone,
    ]
  }

  private func emitChrome() {
    let metrics = chromeMetrics()
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(metrics)
    }
  }

  // MARK: - 通道

  private func handleApp(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getTimeZoneId":
      result(TimeZone.current.identifier)
    case "bringToFront":
      NSApp.activate(ignoringOtherApps: true)
      window?.makeKeyAndOrderFront(nil)
      result(nil)
    case "osVersion":
      result(ProcessInfo.processInfo.operatingSystemVersionString)
    case "architecture":
      result(MacArchitecture.current.map)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleWindow(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getMode":
      result(mode.rawValue)
    case "chrome":
      result(chromeMetrics())
    case "setMode":
      guard let args = call.arguments as? [String: Any],
            let raw = args["mode"] as? String,
            let next = MacWindowMode(rawValue: raw) else {
        return result(FlutterError(code: "bad_mode", message: nil, details: nil))
      }
      applyMode(next, persist: true)
      result(nil)
    case "showAbout":
      NSApp.orderFrontStandardAboutPanel(nil)
      result(nil)
    case "toggleFullScreen":
      window?.toggleFullScreen(nil)
      result(nil)
    case "drag":
      if let event = NSApp.currentEvent {
        window?.performDrag(with: event)
      }
      result(nil)
    case "zoom":
      window?.performZoom(nil)
      result(nil)
    case "hide":
      // 登录项启动：窗口先不弹出来，留在菜单栏（Dock / 状态栏 / 深链可再打开）。
      window?.orderOut(nil)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 版式

  /// 自适应：内容铺满、标题隐藏，顶栏和交通灯合成一条。
  /// 竖屏：恢复系统标题栏占位（标题仍隐藏），任何内容都不会压到交通灯。
  private func applyChrome(for mode: MacWindowMode) {
    guard let window else { return }
    window.titleVisibility = .hidden
    window.backgroundColor = .windowBackgroundColor
    if mode == .phone {
      // 系统标题栏占位且不透明：交通灯不会压到内容，也不会透出桌面。
      window.styleMask.remove(.fullSizeContentView)
      window.titlebarAppearsTransparent = false
    } else {
      window.styleMask.insert(.fullSizeContentView)
      window.titlebarAppearsTransparent = true
    }
  }

  func applyMode(_ next: MacWindowMode, persist: Bool) {
    guard let window else {
      mode = next
      return
    }
    if next == mode, persist == false {
      // 首次启动：按存的版式摆窗口。
    }
    if mode == .adaptive && next == .phone {
      adaptiveFrame = window.frame
    }
    mode = next
    if persist {
      UserDefaults.standard.set(next.rawValue, forKey: Self.modeKey)
    }
    applyChrome(for: next)
    phoneMenuItem?.state = next == .phone ? .on : .off
    emit(["type": "mode", "mode": next.rawValue])
    emitChrome()

    switch next {
    case .phone:
      window.minSize = NSSize(width: 380, height: 600)
      window.maxSize = NSSize(width: 620, height: 1600)
      let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
      let height = min(900, visible.height - 80)
      var frame = window.frame
      frame.size = NSSize(width: 440, height: height)
      frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
      window.setFrame(frame, display: true, animate: true)
    case .adaptive:
      window.minSize = NSSize(width: 860, height: 620)
      window.maxSize = NSSize(width: 10000, height: 10000)
      if let stored = adaptiveFrame, stored.width >= 860, stored.height >= 620 {
        window.setFrame(stored, display: true, animate: true)
      } else {
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let width = min(1180, visible.width - 80)
        let height = min(820, visible.height - 80)
        let frame = NSRect(
          x: visible.midX - width / 2,
          y: visible.midY - height / 2,
          width: width,
          height: height
        )
        window.setFrame(frame, display: true, animate: true)
      }
    }
    // Animated frame changes settle later; re-emit once the layout is final.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.emitChrome() }
  }

  private func emit(_ event: [String: Any]) {
    eventSink?(event)
  }

  fileprivate func setSink(_ sink: FlutterEventSink?) {
    eventSink = sink
    if sink != nil {
      sink?(["type": "mode", "mode": mode.rawValue])
      sink?(chromeMetrics())
    }
  }

  // MARK: - 深链

  /// `dshgo://…`，或 Finder 里用本 App 打开的文件。
  func deliver(uri: String) {
    if linksReady, let channel = linkChannel {
      channel.invokeMethod("link", arguments: ["uri": uri])
    } else {
      pendingLinks.append(uri)
    }
  }

  func handle(urls: [URL]) {
    for url in urls {
      deliver(uri: url.absoluteString)
    }
    showMainWindow()
  }

  /// Dock reopen / link open / menu bar: bring the main window back.
  func showMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    if let window {
      window.makeKeyAndOrderFront(nil)
    } else {
      NSApp.windows.first { $0 is MainFlutterWindow }?.makeKeyAndOrderFront(nil)
    }
  }

  // MARK: - 菜单

  func installMenu() {
    let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "DSH Go Mac"
    let main = NSMenu()

    // 应用
    let appItem = NSMenuItem()
    main.addItem(appItem)
    let appMenu = NSMenu()
    appItem.submenu = appMenu
    appMenu.addItem(withTitle: "关于 \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let taskCenter = NSMenuItem(title: "任务与交付中心…", action: #selector(openTaskCenter(_:)), keyEquivalent: "")
    taskCenter.target = self
    appMenu.addItem(taskCenter)
    if Self.skydiveEnabled {
      let skydive = NSMenuItem(title: "Skydive for Mac（测试版）…", action: #selector(openSkydive(_:)), keyEquivalent: "")
      skydive.target = self
      appMenu.addItem(skydive)
    }
    let settings = NSMenuItem(title: "设置…", action: #selector(openSettingsMenu(_:)), keyEquivalent: ",")
    settings.target = self
    appMenu.addItem(settings)
    appMenu.addItem(.separator())
    let phone = NSMenuItem(title: "竖屏版式", action: #selector(togglePhoneMode(_:)), keyEquivalent: "m")
    phone.keyEquivalentModifierMask = [.command, .shift]
    phone.target = self
    phone.state = mode == .phone ? .on : .off
    phoneMenuItem = phone
    appMenu.addItem(phone)
    appMenu.addItem(.separator())
    let services = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
    let servicesMenu = NSMenu()
    services.submenu = servicesMenu
    appMenu.addItem(services)
    NSApp.servicesMenu = servicesMenu
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "隐藏 \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let hideOthers = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(hideOthers)
    appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "退出 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    // 编辑: standard text-editing shortcuts (IME, selection, copy/paste, undo)
    // only reach Flutter text fields through a responder-chain Edit menu.
    let editItem = NSMenuItem()
    main.addItem(editItem)
    let edit = NSMenu(title: "编辑")
    editItem.submenu = edit
    edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(redo)
    edit.addItem(.separator())
    edit.addItem(withTitle: "剪切", action: Selector(("cut:")), keyEquivalent: "x")
    edit.addItem(withTitle: "复制", action: Selector(("copy:")), keyEquivalent: "c")
    edit.addItem(withTitle: "粘贴", action: Selector(("paste:")), keyEquivalent: "v")
    edit.addItem(withTitle: "全选", action: Selector(("selectAll:")), keyEquivalent: "a")
    edit.addItem(.separator())
    edit.addItem(withTitle: "开始听写", action: Selector(("startDictation:")), keyEquivalent: "")

    // 显示
    let viewItem = NSMenuItem()
    main.addItem(viewItem)
    let view = NSMenu(title: "显示")
    viewItem.submenu = view
    let fullScreen = NSMenuItem(title: "进入全屏", action: #selector(toggleFullScreenAction(_:)), keyEquivalent: "f")
    fullScreen.keyEquivalentModifierMask = [.command, .control]
    fullScreen.target = self
    view.addItem(fullScreen)

    // 窗口
    let windowItem = NSMenuItem()
    main.addItem(windowItem)
    let windowMenu = NSMenu(title: "窗口")
    windowItem.submenu = windowMenu
    windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenu.addItem(withTitle: "进入全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    NSApp.windowsMenu = windowMenu

    // 帮助
    let helpItem = NSMenuItem()
    main.addItem(helpItem)
    let help = NSMenu(title: "帮助")
    helpItem.submenu = help
    let guide = NSMenuItem(title: "DSH Go 使用指南", action: #selector(openGuide(_:)), keyEquivalent: "?")
    guide.keyEquivalentModifierMask = [.command]
    guide.target = self
    help.addItem(guide)
    NSApp.helpMenu = help

    NSApp.mainMenu = main
  }

  /// ⌘, — the standard macOS way into Settings. Goes through the same
  /// `dshgo://open/settings` page link the in-app links use.
  @objc private func openSkydive(_ sender: NSMenuItem) {
    guard Self.skydiveEnabled else { return }
    showMainWindow()
    MacMenuBar.shared.triggerAction("skydive")
  }

  @objc private func openTaskCenter(_ sender: NSMenuItem) {
    showMainWindow()
    MacMenuBar.shared.triggerAction("tasks")
  }

  @objc private func openSettingsMenu(_ sender: NSMenuItem) {
    showMainWindow()
    deliver(uri: "dshgo://open/settings")
  }

  @objc private func togglePhoneMode(_ sender: NSMenuItem) {
    applyMode(mode == .phone ? .adaptive : .phone, persist: true)
  }

  @objc private func toggleFullScreenAction(_ sender: NSMenuItem) {
    window?.toggleFullScreen(nil)
  }

  @objc private func openGuide(_ sender: NSMenuItem) {
    if let url = URL(string: "https://forum.dshtui.com") {
      NSWorkspace.shared.open(url)
    }
  }
}

/// `dsh/window/events`
private final class WindowStreamHandler: NSObject, FlutterStreamHandler {
  weak var host: MacHost?
  init(host: MacHost) { self.host = host }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    host?.setSink(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    host?.setSink(nil)
    return nil
  }
}

/// Mac 上不适用、但 Dart 会调到的通道：给一个明确的答复，而不是 MissingPluginException。
enum MacStubs {
  static func attach(messenger: FlutterBinaryMessenger) {
    register("dsh/launch", messenger) { call, result in
      switch call.method {
      case "begin", "snapshot":
        result(nil) // 没有 Android 12 的系统启动画面
      case "reveal":
        result(false)
      default:
        result(nil)
      }
    }
    register("dsh/launch_clip", messenger) { _, result in result(nil) }
    register("dsh/share", messenger) { call, result in
      switch call.method {
      case "ready": result(true)
      default: result(nil)
      }
    }
    register("dsh/shortcuts", messenger) { call, result in
      // 桌面图标快捷方式在 Mac 上不存在；记住最近对话只对 Android 桌面有用。
      switch call.method {
      case "ready": result(true)
      default: result(nil)
      }
    }
    register("dsh/launcher_icon", messenger) { _, result in result(nil) }
    register("dsh/picture_shortcut", messenger) { _, result in result(nil) }
    register("dsh/dynamic_color", messenger) { _, result in result(nil) }
    register("dsh/islands", messenger) { call, result in
      switch call.method {
      case "device": result(["sdk": 0, "manufacturer": "Apple", "model": "Mac"])
      case "appPss": result(0)
      default: result(nil)
      }
    }
    register("dsh/native-media", messenger) { call, result in
      switch call.method {
      case "capabilities":
        result(["audio": false, "video": false, "overlay": false, "speech": false])
      default:
        result(nil)
      }
    }
    register("dsh/native-files", messenger) { call, result in
      switch call.method {
      case "capabilities":
        result(["files": false])
      default:
        result(nil)
      }
    }
    register("dsh/diagnostics", messenger) { call, result in
      switch call.method {
      case "info":
        result([
          "app": ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"],
          "device": ["model": "Mac", "os": "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"],
          "manifest": [:],
          "voice": [:],
        ])
      default:
        result(nil)
      }
    }
    register("dsh/usage", messenger) { call, result in
      switch call.method {
      case "device":
        result([String: Any]())
      default:
        result(nil)
      }
    }
    register("dsh/update", messenger) { call, result in
      switch call.method {
      case "info":
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1") ?? 1
        result([
          "versionName": version,
          "versionCode": build,
          "abi": "arm64",
          "canRequestInstalls": false,
        ])
      case "canRequestInstalls":
        result(false)
      case "openInstallPermission":
        result(false)
      case "openWithSystem":
        if let args = call.arguments as? [String: Any], let path = args["path"] as? String {
          NSWorkspace.shared.open(URL(fileURLWithPath: path))
          result(true)
        } else {
          result(false)
        }
      default:
        result(nil)
      }
    }
  }

  private static func register(
    _ name: String,
    _ messenger: FlutterBinaryMessenger,
    _ handler: @escaping (FlutterMethodCall, @escaping FlutterResult) -> Void
  ) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler(handler)
  }
}


// MARK: - 菜单栏 Live Activity


/// 状态栏胶囊：引擎/回合/待批准的直接映射，点开是 popover。
/// Dart 通过 `dsh/menubar` 推 `state`，这里通过 `action` 回动作。
final class MacMenuBar: NSObject {
  static let shared = MacMenuBar()

  private var statusItem: NSStatusItem?
  private var popover: NSPopover?
  private var panel: MacMenuBarPanel?
  private var channel: FlutterMethodChannel?
  private var state: [String: Any] = [:]
  /// Whether a turn is running, so quitting can warn before interrupting it.
  private(set) var running = false

  func attach(messenger: FlutterBinaryMessenger) {
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      button.image = NSImage(systemSymbolName: "water.waves", accessibilityDescription: "DSH Go")
      button.imagePosition = .imageLeading
      button.target = self
      button.action = #selector(togglePopover)
      button.sendAction(on: [.leftMouseUp])
    }
    statusItem = item

    let panel = MacMenuBarPanel()
    panel.onAction = { [weak self] name in self?.perform(name) }
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = panel
    self.panel = panel
    self.popover = popover

    let channel = FlutterMethodChannel(name: "dsh/menubar", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "state", let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.apply(args)
      result(nil)
    }
    self.channel = channel
    registerQuickTaskHotKey()
  }

  /// Native menu items route through the same action channel the menu-bar panel uses.
  func triggerAction(_ name: String) {
    channel?.invokeMethod("action", arguments: name)
  }

  // MARK: - 全局快捷键 ⌥Space：唤起快速任务输入框

  private var hotKeyRef: EventHotKeyRef?
  private var hotKeyHandler: EventHandlerRef?

  private func registerQuickTaskHotKey() {
    guard hotKeyRef == nil else { return }
    var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let pointer = Unmanaged.passUnretained(self).toOpaque()
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, userData -> OSStatus in
        guard let event, let userData else { return noErr }
        var hotKey = EventHotKeyID()
        GetEventParameter(
          event,
          EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID),
          nil,
          MemoryLayout<EventHotKeyID>.size,
          nil,
          &hotKey
        )
        if hotKey.id == 1 {
          let bar = Unmanaged<MacMenuBar>.fromOpaque(userData).takeUnretainedValue()
          DispatchQueue.main.async { bar.triggerQuickTask() }
        }
        return noErr
      },
      1,
      &eventType,
      pointer,
      &hotKeyHandler
    )
    let id = EventHotKeyID(signature: OSType(0x44534D43), id: 1) // 'DSMC'
    RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
  }

  private func triggerQuickTask() {
    showWindow()
    channel?.invokeMethod("action", arguments: "quickTask")
  }

  private func apply(_ args: [String: Any]) {
    state = args
    guard let button = statusItem?.button else { return }
    let running = args["running"] as? Bool ?? false
    self.running = running
    let pending = args["pending"] as? Int ?? 0
    let done = args["done"] as? Bool ?? false
    let elapsed = args["elapsed"] as? Int ?? 0
    let host = args["host"] as? String ?? ""

    let symbol: String
    var tint: NSColor?
    if running {
      symbol = "waveform"
      tint = .controlAccentColor
    } else if pending > 0 {
      symbol = "exclamationmark.circle.fill"
      tint = .systemOrange
    } else if done {
      symbol = "checkmark.circle.fill"
      tint = .systemGreen
    } else {
      symbol = "water.waves"
    }
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "DSH Go")
    button.contentTintColor = tint
    button.title = running ? " \(elapsed)s" : (pending > 0 ? " \(pending)" : "")
    statusItem?.length = button.title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
    button.toolTip = running ? "\(host) · 回合进行中 \(elapsed)s" : (pending > 0 ? "\(host) · \(pending) 个待批准" : host)

    updatePulse(pending > 0)
    panel?.apply(args)
  }

  private func updatePulse(_ on: Bool) {
    guard let button = statusItem?.button else { return }
    button.wantsLayer = true
    guard let layer = button.layer else { return }
    if on && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      if layer.animation(forKey: "pulse") != nil { return }
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = 1.0
      animation.toValue = 0.45
      animation.duration = 0.9
      animation.autoreverses = true
      animation.repeatCount = .infinity
      layer.add(animation, forKey: "pulse")
    } else {
      layer.removeAnimation(forKey: "pulse")
      layer.opacity = 1
    }
  }

  @objc private func togglePopover() {
    guard let popover, let button = statusItem?.button else { return }
    if popover.isShown {
      popover.performClose(nil)
      return
    }
    panel?.apply(state)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func perform(_ name: String) {
    popover?.performClose(nil)
    showWindow()
    if name != "openWindow" {
      channel?.invokeMethod("action", arguments: name)
    }
  }

  private func showWindow() {
    NSApp.activate(ignoringOtherApps: true)
    let window = NSApp.windows.first { $0 is MainFlutterWindow }
      ?? NSApp.windows.first { $0.contentViewController is FlutterViewController }
    window?.makeKeyAndOrderFront(nil)
  }
}

private final class MacMenuBarPanel: NSViewController {
  var onAction: ((String) -> Void)?

  private let stack = NSStackView()

  override func loadView() {
    let root = NSView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
      root.widthAnchor.constraint(equalToConstant: 272),
    ])
    view = root
  }

  func apply(_ state: [String: Any]) {
    let running = state["running"] as? Bool ?? false
    let pending = state["pending"] as? Int ?? 0
    let elapsed = state["elapsed"] as? Int ?? 0
    let host = state["host"] as? String ?? "DSH Go Mac"
    let kind = state["pendingKind"] as? String

    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

    stack.addArrangedSubview(label("DSH Go Mac", size: 13, weight: .semibold))
    stack.addArrangedSubview(label(host, size: 11, color: .secondaryLabelColor))

    let status = running
      ? "回合进行中 · \(elapsed)s"
      : pending > 0
      ? "\(pending) 个待批准"
      : "空闲"
    stack.addArrangedSubview(label(status, size: 12, color: running ? .controlAccentColor : (pending > 0 ? .systemOrange : .secondaryLabelColor)))

    if pending > 0 {
      let kindText = kind == "approval" ? "批准" : (kind == "plan" ? "计划" : (kind == "question" ? "提问" : "确认"))
      stack.addArrangedSubview(button("去处理\(kindText)", action: "openPending", prominent: true))
    }

    stack.addArrangedSubview(button("快速任务  ⌥Space", action: "quickTask", prominent: true))

    let row = NSStackView()
    row.orientation = .horizontal
    row.spacing = 8
    if running {
      row.addArrangedSubview(button("停止", action: "stop", prominent: false))
    }
    row.addArrangedSubview(button("新建对话", action: "newChat", prominent: false))
    row.addArrangedSubview(button("打开窗口", action: "openWindow", prominent: false))
    stack.addArrangedSubview(row)

    preferredContentSize = NSSize(width: 272, height: stack.fittingSize.height + 24)
    view.layoutSubtreeIfNeeded()
  }

  private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = NSFont.systemFont(ofSize: size, weight: weight)
    field.textColor = color
    return field
  }

  private func button(_ title: String, action: String, prominent: Bool) -> NSButton {
    let button = NSButton(title: title, target: self, action: #selector(tapped(_:)))
    button.identifier = NSUserInterfaceItemIdentifier(action)
    button.bezelStyle = .rounded
    button.controlSize = .small
    if prominent {
      button.contentTintColor = .systemOrange
    }
    return button
  }

  @objc private func tapped(_ sender: NSButton) {
    guard let name = sender.identifier?.rawValue else { return }
    onAction?(name)
  }
}



// MARK: - 性能快照与系统压力（dsh/performance）

/// macOS 自动性能分档：物理内存、CPU 核心、热状态与内存压力。
/// 8GB 统一内存的 M1 归为 low，自动模式默认走轻量效果；热或内存压力升高时
/// 降级为 lightweight，回到正常后恢复。
final class MacPerformance: NSObject, FlutterStreamHandler {
  static let shared = MacPerformance()

  private var methodChannel: FlutterMethodChannel?
  private var eventChannel: FlutterEventChannel?
  private var sink: FlutterEventSink?
  private var sequence = 0
  private var observers: [NSObjectProtocol] = []
  private var memorySource: DispatchSourceMemoryPressure?

  func attach(messenger: FlutterBinaryMessenger) {
    guard methodChannel == nil else { return }
    let methods = FlutterMethodChannel(name: "dsh/performance", binaryMessenger: messenger)
    methods.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "snapshot":
        result(self?.snapshot() ?? [:])
      case "setFrameCache":
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    methodChannel = methods
    let events = FlutterEventChannel(name: "dsh/performance/events", binaryMessenger: messenger)
    events.setStreamHandler(self)
    eventChannel = events
  }

  private var tier: String {
    let bytes = ProcessInfo.processInfo.physicalMemory
    if bytes <= 9 * 1024 * 1024 * 1024 { return "low" }
    if bytes <= 20 * 1024 * 1024 * 1024 { return "medium" }
    return "high"
  }

  private var memoryPressureLevel: Int32 {
    var level: Int32 = 1
    var size = MemoryLayout<Int32>.size
    if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) != 0 { return 1 }
    return level
  }

  private func thermalName(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "nominal"
    }
  }

  private func snapshot() -> [String: Any] {
    sequence += 1
    let thermal = ProcessInfo.processInfo.thermalState
    let pressure = memoryPressureLevel
    let lightweight = thermal == .serious || thermal == .critical || pressure >= 2
    return [
      "sequence": sequence,
      "device": [
        "tier": tier,
        "memoryBytes": ProcessInfo.processInfo.physicalMemory,
        "cores": ProcessInfo.processInfo.processorCount,
        "platform": "macos",
      ],
      "thermal": [
        "state": thermalName(thermal),
        "lightweight": lightweight,
        "memoryPressure": pressure,
      ],
    ]
  }

  private func emit() {
    sink?(snapshot())
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    startMonitoring()
    events(snapshot())
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    stopMonitoring()
    return nil
  }

  private func startMonitoring() {
    if observers.isEmpty {
      let observer = NotificationCenter.default.addObserver(
        forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.emit() }
      observers.append(observer)
    }
    if memorySource == nil {
      let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
      source.setEventHandler { [weak self] in self?.emit() }
      source.resume()
      memorySource = source
    }
  }

  private func stopMonitoring() {
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers.removeAll()
    memorySource?.cancel()
    memorySource = nil
  }
}

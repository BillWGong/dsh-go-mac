import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// `keyAEQuitReason`：系统注销、重启、关机时发出的退出事件。
  private static let quitReason = AEKeyword(0x7768_793F) // 'why?'

  private var openedAtLogin: Bool?
  private var waiting: [(Bool) -> Void] = []
  private var launch: NSObjectProtocol?

  override init() {
    super.init()
    launch = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
    ) { [weak self] _ in
      // 打开 App 的事件只在启动这一下拿得到：判断是不是登录项拉起的。
      let event = NSAppleEventManager.shared().currentAppleEvent
      let reason = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
      self?.settleLaunch(
        event?.eventID == AEEventID(kAEOpenApplication) && reason == OSType(keyAELaunchedAsLogInItem))
    }
  }

  /// 是否由登录项启动；启动完成后回答。
  func whenLaunched(_ answer: @escaping (Bool) -> Void) {
    if let openedAtLogin { answer(openedAtLogin) } else { waiting.append(answer) }
  }

  private func settleLaunch(_ atLogin: Bool) {
    openedAtLogin = atLogin
    waiting.forEach { $0(atLogin) }
    waiting = []
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // 菜单栏按 Mac 习惯重排（原版 Android 没有菜单）。
    MacHost.shared.installMenu()
    super.applicationDidFinishLaunching(notification)
  }

  /// Closing the last window keeps the app (and a running turn) alive in the
  /// Dock, as standard macOS apps do; Dock reopen or a link brings it back.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      MacHost.shared.showMainWindow()
    }
    return true
  }

  /// Quitting during a running turn asks first; closing the window is the
  /// non-destructive "keep working in the background" path.
  /// 注销 / 重启 / 关机时系统只等一会儿，弹确认框会被当成拒绝并中断注销，直接放行。
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: Self.quitReason) != nil {
      // Dart 收不到正常退出回调：给下一次启动留标记，别把系统关机算成异常退出。
      UserDefaults.standard.set(true, forKey: "flutter.dsh_pending_system_quit")
      return .terminateNow
    }
    guard MacMenuBar.shared.running else {
      // 空闲退出也交给 Flutter：Dart 的 onExitRequested 记录正常退出并停掉本机引擎，
      // 直接 terminateNow 会跳过清理（引擎被断管退出、下次启动误记异常退出）。
      return super.applicationShouldTerminate(sender)
    }
    let alert = NSAlert()
    alert.messageText = "DSH 仍在执行任务"
    alert.informativeText = "退出会中断正在进行的回合并停止本机引擎。可以取消退出，关闭窗口让任务在后台继续。"
    alert.addButton(withTitle: "继续后台运行")
    alert.addButton(withTitle: "仍然退出")
    return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : super.applicationShouldTerminate(sender)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// `open dshgo://…`、Finder 里「用 DSH Go 打开」、以及分享扩展交给本 App 的 URL。
  override func application(_ application: NSApplication, open urls: [URL]) {
    MacHost.shared.handle(urls: urls)
  }
}

import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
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
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard MacMenuBar.shared.running else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "DSH 仍在执行任务"
    alert.informativeText = "退出会中断正在进行的回合并停止本机引擎。可以取消退出，关闭窗口让任务在后台继续。"
    alert.addButton(withTitle: "继续后台运行")
    alert.addButton(withTitle: "仍然退出")
    return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// `open dshgo://…`、Finder 里「用 DSH Go 打开」、以及分享扩展交给本 App 的 URL。
  override func application(_ application: NSApplication, open urls: [URL]) {
    MacHost.shared.handle(urls: urls)
  }
}

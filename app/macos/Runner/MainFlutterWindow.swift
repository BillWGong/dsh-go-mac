import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private static let frameAutosaveName = "DSHGoMacMainWindow"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 桌面窗口：标题、最小尺寸、居中；版式（自适应 / 手机）由 MacHost 决定。
    self.title = "DSH Go Mac"
    self.minSize = NSSize(width: 860, height: 620)
    // 隔离测试数据模式（DSH_GO_ISOLATED_HOME）下不读写用户记住的窗口位置。
    let isolated = (ProcessInfo.processInfo.environment["DSH_GO_ISOLATED_HOME"] ?? "").isEmpty == false
    // Restore the previous size/position across launches; default only when
    // there is no saved frame yet.
    if isolated || !self.setFrameUsingName(Self.frameAutosaveName) {
      self.setContentSize(NSSize(width: 1180, height: 820))
      self.center()
    }
    if !isolated {
      self.setFrameAutosaveName(Self.frameAutosaveName)
    }
    self.isReleasedWhenClosed = false
    self.tabbingMode = .disallowed

    RegisterGeneratedPlugins(registry: flutterViewController)
    MacHost.shared.attach(window: self, controller: flutterViewController)

    super.awakeFromNib()
  }
}

// MARK: - 拖进来的文件 / 文件夹

extension MainFlutterWindow: NSDraggingDestination {
  func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    MacDesktopChannel.shared.dragEntered(sender)
  }

  func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    MacDesktopChannel.shared.dragUpdated()
  }

  func draggingExited(_ sender: (any NSDraggingInfo)?) {
    MacDesktopChannel.shared.dragLeft()
  }

  func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    MacDesktopChannel.shared.dropped(sender)
  }
}

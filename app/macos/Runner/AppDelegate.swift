import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationDidFinishLaunching(_ notification: Notification) {
    // 主窗口就绪后，创建独立引擎浮窗：与主窗不同引擎、不同 isolate，
    // 主窗关闭后浮窗仍常驻。
    FloatingWindowController.shared.show()
  }

  /// 主窗全部关闭后仍保留应用进程，让独立浮窗继续常驻。
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// Finder「打开方式」或拖到 Dock 图标。
  override func application(_ sender: NSApplication, openFiles filenames: [String]) {
    NativeTools.handleIncomingFiles(filenames)
    sender.reply(toOpenOrPrint: .success)
  }

  /// Finder 右键「服务 → 用 Astra 转换」（NSServices）。
  @objc func openFiles(
    _ pboard: NSPasteboard,
    userData: String,
    error: AutoreleasingUnsafeMutablePointer<NSString>
  ) {
    guard let urls = pboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] else {
      return
    }
    NativeTools.handleIncomingFiles(urls.map { $0.path })
  }
}

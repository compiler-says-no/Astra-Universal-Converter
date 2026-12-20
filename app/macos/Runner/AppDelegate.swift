import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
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

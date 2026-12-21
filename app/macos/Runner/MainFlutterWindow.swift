import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    let screenFrame = self.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let width: CGFloat = 1160
    let height: CGFloat = 780
    let origin = NSPoint(
      x: screenFrame.midX - width / 2,
      y: screenFrame.midY - height / 2
    )
    self.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    self.minSize = NSSize(width: 880, height: 620)
    self.title = "Astra Universal Converter"

    RegisterGeneratedPlugins(registry: flutterViewController)
    NativeTools.register(with: flutterViewController)
    MainWindowController.shared.mainWindow = self

    super.awakeFromNib()
  }
}

import Cocoa
import FlutterMacOS

/// 无边框、可成为 key window 的浮窗。
final class FloatingPanelWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

/// 独立引擎浮窗：一个单独的 NSWindow + 单独的 FlutterEngine，
/// 与主窗口不在同一引擎、同一 isolate。主窗口关闭后浮窗仍常驻；
/// 浮窗关闭后应用进程继续保留（由原生控制退出）。
///
/// 收起时窗口只有圆点大小，展开时窗口由 Dart 侧按面板尺寸调整；
/// 拖动由原生直接移动窗口，因此圆点可以在整个桌面范围自由移动。
final class FloatingWindowController: NSObject {
  static let shared = FloatingWindowController()

  private var engine: FlutterEngine?
  private var window: NSWindow?
  private var channel: FlutterMethodChannel?
  private var contentView: NSView?

  /// 拖动起点：鼠标位置与窗口原点（AppKit 屏幕坐标，左下角原点）。
  private var dragAnchorMouse: NSPoint?
  private var dragWindowOrigin: NSPoint?

  private override init() {
    super.init()
  }

  /// 创建并展示独立浮窗。入口函数在 Dart 侧：`quickConvertWindowMain`。
  func show() {
    if window != nil {
      bringToFront()
      return
    }

    let project = FlutterDartProject()
    let engine = FlutterEngine(
      name: "quick-convert",
      project: project,
      allowHeadlessExecution: true
    )
    self.engine = engine

    let vc = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    self.contentView = vc.view

    // 初始与圆点同尺寸，位置放在主屏右侧居中；随后 Dart 侧会用几何通道校正。
    let initialSize = NSSize(width: 72, height: 72)
    let window = FloatingPanelWindow(
      contentRect: NSRect(origin: .zero, size: initialSize),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentViewController = vc
    window.setContentSize(initialSize)
    window.isOpaque = false
    window.backgroundColor = .clear
    // 同时把 FlutterView 的默认黑底设为透明，否则窗口透明会透出引擎黑色。
    vc.backgroundColor = .clear
    // 不要系统窗口阴影：透明小窗的阴影会变成圆点外围的一圈灰弧。
    window.hasShadow = false
    window.level = .floating
    window.collectionBehavior = [
      .canJoinAllSpaces,
      .stationary,
      .fullScreenAuxiliary,
    ]
    window.isMovableByWindowBackground = false
    positionInitially(window)

    // 引擎立即以独立入口启动；VC 的 viewWillAppear 检测到 running 后不会再
    // 调用默认 main()。显式 setContentSize 保证窗口初始帧不是 1×1。
    _ = engine.run(withEntrypoint: "quickConvertWindowMain")

    // 方法通道：挂在浮窗自己的引擎 messenger 上，只在浮窗 isolate 内通信。
    let channel = FlutterMethodChannel(
      name: "universal_converter/native",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    self.window = window

    window.orderFrontRegardless()
  }

  private func positionInitially(_ window: NSWindow) {
    guard let visible = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame else {
      window.center()
      return
    }
    let size = window.frame.size
    let origin = NSPoint(
      x: visible.maxX - size.width - 32,
      y: visible.midY - size.height / 2
    )
    window.setFrameOrigin(origin)
  }

  /// 把浮窗显示并置顶（快捷键 / 主窗入口调用）。
  func bringToFront() {
    guard let window else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: false)
  }

  func close() {
    window?.orderOut(nil)
    channel?.setMethodCallHandler(nil)
    channel = nil
    engine = nil
    window = nil
    contentView = nil
  }

  // MARK: - 几何与拖动（屏幕坐标：左上角为原点、y 向下，逻辑点）

  /// 全局屏幕坐标系的顶部 y（主屏在 AppKit 中位于 (0,0)，取原点在 (0,0) 的屏幕）。
  private func globalTop() -> CGFloat {
    let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero })
      ?? NSScreen.screens.first
    return primary?.frame.maxY ?? 0
  }

  private func rectDict(_ rect: NSRect) -> [String: Double] {
    let top = globalTop()
    return [
      "x": Double(rect.minX),
      "y": Double(top - rect.maxY),
      "width": Double(rect.width),
      "height": Double(rect.height),
    ]
  }

  private func currentScreen() -> NSScreen? {
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
      ?? window?.screen
      ?? NSScreen.main
  }

  private func geometry() -> [String: Any] {
    guard let window else { return [:] }
    let visible = currentScreen()?.visibleFrame ?? window.frame
    return [
      "window": rectDict(window.frame),
      "screen": rectDict(visible),
    ]
  }

  private func applyFrame(_ args: [String: Any]) -> Bool {
    guard let window,
          let x = (args["x"] as? NSNumber)?.doubleValue,
          let y = (args["y"] as? NSNumber)?.doubleValue,
          let width = (args["width"] as? NSNumber)?.doubleValue,
          let height = (args["height"] as? NSNumber)?.doubleValue else {
      return false
    }
    let top = globalTop()
    let rect = NSRect(
      x: x,
      y: top - y - height,
      width: max(width, 1),
      height: max(height, 1)
    )
    window.setFrame(rect, display: true)
    return true
  }

  private func beginDrag() {
    dragAnchorMouse = NSEvent.mouseLocation
    dragWindowOrigin = window?.frame.origin
  }

  /// 根据鼠标当前位置移动窗口，返回相对拖动起点的位移距离。
  private func updateDrag() -> Double {
    guard let window, let anchor = dragAnchorMouse, let origin = dragWindowOrigin else {
      return 0
    }
    let current = NSEvent.mouseLocation
    let dx = current.x - anchor.x
    let dy = current.y - anchor.y
    let distance = (dx * dx + dy * dy).squareRoot()
    // 小抖动不移窗，避免“点击”时圆点轻微漂移。
    if distance <= 3 {
      return distance
    }
    var next = NSPoint(x: origin.x + dx, y: origin.y + dy)
    if let visible = currentScreen()?.visibleFrame {
      let size = window.frame.size
      next.x = min(max(next.x, visible.minX), max(visible.minX, visible.maxX - size.width))
      next.y = min(max(next.y, visible.minY), max(visible.minY, visible.maxY - size.height))
    }
    window.setFrameOrigin(next)
    return distance
  }

  private func endDrag() {
    dragAnchorMouse = nil
    dragWindowOrigin = nil
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setFloatingMode":
      // 独立浮窗本身已常驻置顶，无需再切换主窗层级。
      result(true)
    case "revealMainWindow":
      MainWindowController.shared.revealMainWindow()
      result(true)
    case "revealFloatingWindow":
      bringToFront()
      result(true)
    case "hideMainWindow":
      mainWindow()?.orderOut(nil)
      result(true)
    case "quitApplication":
      NSApp.terminate(nil)
      result(true)
    case "cursorPosition":
      let vx = window?.contentView?.bounds ?? .zero
      result(["x": Double(vx.midX), "y": Double(vx.midY)])
    case "floatingWindowGeometry":
      result(geometry())
    case "setFloatingWindowFrame":
      result(applyFrame(call.arguments as? [String: Any] ?? [:]))
    case "beginFloatingDrag":
      beginDrag()
      result(true)
    case "updateFloatingDrag":
      result(updateDrag())
    case "endFloatingDrag":
      endDrag()
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func mainWindow() -> NSWindow? {
    MainWindowController.shared.mainWindow
  }
}

/// 主窗口引用与唤回，供浮窗侧通道调用。
final class MainWindowController: NSObject {
  static let shared = MainWindowController()
  weak var mainWindow: NSWindow?

  private override init() {}

  func revealMainWindow() {
    guard let window = mainWindow else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}
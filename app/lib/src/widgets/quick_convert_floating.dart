import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../services/conversion_service.dart';
import '../theme.dart';
import 'quick_convert_panel.dart';

/// 独立引擎浮窗内的快捷转换小圆窗。
///
/// 由 macOS 原生侧为它单独创建一个 NSWindow + FlutterEngine（入口
/// `quickConvertWindowMain`），与主窗口不在同一引擎、同一 isolate，
/// 主窗口关闭/退出后浮窗仍常驻。
///
/// 收起时窗口与圆点同尺寸（72×72），拖动由原生直接移动整个窗口，
/// 所以圆点可以在整个桌面范围内自由移动；展开时窗口放大为“面板 + 圆点”。
class QuickConvertFloatingWindow extends StatefulWidget {
  const QuickConvertFloatingWindow({super.key});

  @override
  State<QuickConvertFloatingWindow> createState() =>
      _QuickConvertFloatingWindowState();
}

class _QuickConvertFloatingWindowState
    extends State<QuickConvertFloatingWindow> {
  /// 圆点直径。
  static const double _dotSize = 72;

  /// 展开面板与圆点之间的间距。
  static const double _gap = 12;

  /// 面板宽度。
  static const double _panelWidth = 420;

  /// 面板固定高度（与面板内固定 300px 环形菜单 + 头部匹配）。
  static const double _panelHeight = 500;

  /// 展开窗口四周留给圆角与投影的留白。
  static const double _pad = 28;

  /// 上下展开时的窗口尺寸（面板 + 间距 + 圆点）。
  static const double _verticalWidth = _panelWidth + _pad * 2;
  static const double _verticalHeight =
      _panelHeight + _gap + _dotSize + _pad * 2;

  /// 左右展开时的窗口尺寸（圆点 + 间距 + 面板）。
  static const double _horizontalWidth =
      _panelWidth + _gap + _dotSize + _pad * 2;
  static const double _horizontalHeight = _panelHeight + _pad * 2;

  /// 圆点在屏幕上的左上角（屏幕坐标：左上角原点、y 向下，逻辑像素）。
  Offset _dotPos = Offset.zero;

  /// 展开时：圆点与面板在窗口内的本地坐标。
  Offset _dotLocal = Offset.zero;
  Offset _panelLocal = const Offset(_pad, _pad);

  bool _expanded = false;
  bool _dragging = false;
  bool _dragMoved = false;
  bool _hoveringDot = false;
  bool _dragActive = false;

  /// 拖到圆点上的文件路径：展开面板后由 [QuickConvertPanel] 载入。
  String? _pendingPath;
  int _panelRevision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 独立引擎浮窗：通知原生把这个独立窗口切到置顶悬浮层级（macOS）。
      await ConversionService.setFloatingMode(true);
      await _initFromNative();
    });
  }

  @override
  void dispose() {
    ConversionService.setFloatingMode(false);
    super.dispose();
  }

  Future<void> _initFromNative() async {
    final geo = await ConversionService.floatingWindowGeometry();
    if (!mounted) return;
    if (geo == null) {
      // 非 macOS 环境回退：直接在当前窗口内显示。
      return;
    }
    final screen = geo.screen;
    final pos = Offset(
      math.max(screen.left + 16, screen.right - _dotSize - 32),
      math.max(
        screen.top + 16,
        screen.top + screen.height / 2 - _dotSize / 2,
      ),
    );
    await ConversionService.setFloatingWindowFrame(
      Rect.fromLTWH(pos.dx, pos.dy, _dotSize, _dotSize),
      regions: _dotRegion(Offset.zero),
    );
    if (!mounted) return;
    setState(() {
      _dotPos = pos;
      _dotLocal = Offset.zero;
    });
  }

  Future<void> _hideMain() async => ConversionService.hideMainWindow();

  Future<void> _revealMain() async => ConversionService.revealMainWindow();

  Future<void> _quitApp() async => ConversionService.quitApplication();

  // ---------------------------------------------------------------------------
  // 展开 / 收起：由 Dart 计算窗口矩形并让原生调整窗口大小与位置，
  // 始终保持圆点在屏幕上的位置不变。
  // ---------------------------------------------------------------------------

  Future<void> _expand() async {
    if (_expanded) return;
    final geo = await ConversionService.floatingWindowGeometry();
    if (!mounted) return;
    if (geo == null) {
      setState(() => _expanded = true);
      return;
    }

    final screen = geo.screen;
    final dotPos = _dotPos;
    final spaceAbove = dotPos.dy - screen.top;
    final spaceBelow = screen.bottom - (dotPos.dy + _dotSize);
    final spaceLeft = dotPos.dx - screen.left;
    final spaceRight = screen.right - (dotPos.dx + _dotSize);
    // 面板放在对应方向时需要的空间（面板尺寸 + 间距 + 外侧留白）。
    const neededVertical = _panelHeight + _gap + _pad;
    const neededHorizontal = _panelWidth + _gap + _pad;

    // 优先上下展开；圆点在屏幕纵向中间带、上下都放不下时改为左右展开。
    final String mode;
    if (spaceAbove >= neededVertical) {
      mode = 'above';
    } else if (spaceBelow >= neededVertical) {
      mode = 'below';
    } else if (spaceLeft >= neededHorizontal) {
      mode = 'left';
    } else if (spaceRight >= neededHorizontal) {
      mode = 'right';
    } else if (spaceAbove >= spaceBelow) {
      mode = 'above';
    } else {
      mode = 'below';
    }

    final bool vertical = mode == 'above' || mode == 'below';
    final double w = vertical ? _verticalWidth : _horizontalWidth;
    final double h = vertical ? _verticalHeight : _horizontalHeight;

    double left;
    double top;
    switch (mode) {
      case 'above':
        left = dotPos.dx + _dotSize / 2 - _panelWidth / 2 - _pad;
        top = dotPos.dy + _dotSize + _pad - h;
      case 'below':
        left = dotPos.dx + _dotSize / 2 - _panelWidth / 2 - _pad;
        top = dotPos.dy - _pad;
      case 'left':
        left = dotPos.dx - _gap - _panelWidth - _pad;
        top = dotPos.dy + _dotSize / 2 - _panelHeight / 2 - _pad;
      default: // right
        left = dotPos.dx - _pad;
        top = dotPos.dy + _dotSize / 2 - _panelHeight / 2 - _pad;
    }
    left = left
        .clamp(screen.left, math.max(screen.left, screen.right - w))
        .toDouble();
    top =
        top.clamp(screen.top, math.max(screen.top, screen.bottom - h)).toDouble();

    final dotLocal = Offset(dotPos.dx - left, dotPos.dy - top);
    final Offset rawPanel;
    switch (mode) {
      case 'above':
        rawPanel = Offset(_pad, dotLocal.dy - _gap - _panelHeight);
      case 'below':
        rawPanel = Offset(_pad, dotLocal.dy + _dotSize + _gap);
      case 'left':
        rawPanel = const Offset(_pad, _pad);
      default: // right
        rawPanel = Offset(dotLocal.dx + _dotSize + _gap, _pad);
    }
    // 面板始终完整留在窗口内（极小的屏幕下可能压到圆点，圆点绘制在面板之上）。
    final panelLocal = Offset(
      rawPanel.dx.clamp(_pad, w - _pad - _panelWidth).toDouble(),
      rawPanel.dy.clamp(_pad, h - _pad - _panelHeight).toDouble(),
    );

    setState(() {
      _expanded = true;
      _dotLocal = dotLocal;
      _panelLocal = panelLocal;
    });
    await ConversionService.setFloatingWindowFrame(
      Rect.fromLTWH(left, top, w, h),
      regions: [
        ..._panelRegion(panelLocal),
        ..._dotRegion(dotLocal),
      ],
    );
  }

  /// 圆点的圆形可见区域（窗口内本地坐标，Windows 原生据此裁剪窗口）。
  List<Map<String, double>> _dotRegion(Offset local) => [
        {
          'x': local.dx,
          'y': local.dy,
          'width': _dotSize,
          'height': _dotSize,
          'radius': _dotSize / 2,
        },
      ];

  /// 面板的圆角矩形可见区域。
  List<Map<String, double>> _panelRegion(Offset local) => [
        {
          'x': local.dx,
          'y': local.dy,
          'width': _panelWidth,
          'height': _panelHeight,
          'radius': 20,
        },
      ];

  Future<void> _collapse() async {
    if (!_expanded) return;
    setState(() {
      _expanded = false;
      _dotLocal = Offset.zero;
      _panelLocal = const Offset(_pad, _pad);
    });
    await ConversionService.setFloatingWindowFrame(
      Rect.fromLTWH(_dotPos.dx, _dotPos.dy, _dotSize, _dotSize),
      regions: _dotRegion(Offset.zero),
    );
  }

  void _onDotTap() {
    // 拖动结束时 Flutter 看到的仍是一次“原地点击”（窗口跟着鼠标走，本地坐标没变），
    // 用这个标记吞掉它；标记在下一次按下时清零。
    if (_dragMoved) return;
    if (_expanded) {
      _collapse();
    } else {
      _expand();
    }
  }

  void _openWithFiles(List<String> paths) {
    if (paths.isEmpty) return;
    _pendingPath = paths.first;
    _panelRevision++;
    if (_expanded) {
      setState(() {});
    } else {
      _expand();
    }
  }

  // ---------------------------------------------------------------------------
  // 拖动：原生跟随鼠标移动整个窗口（本地指针坐标不参与计算，避免窗口跟随
  // 鼠标后本地坐标不变的问题）。
  // ---------------------------------------------------------------------------

  void _onDotPointerDown(PointerDownEvent event) {
    _dragMoved = false;
    setState(() => _dragging = true);
    ConversionService.beginFloatingDrag();
  }

  void _onDotPointerMove(PointerMoveEvent event) {
    if (!_dragging) return;
    ConversionService.updateFloatingDrag().then((moved) {
      if (moved > 4 && !_dragMoved && mounted) {
        setState(() => _dragMoved = true);
      }
    });
  }

  Future<void> _onDotPointerUp() async {
    if (!_dragging) return;
    await ConversionService.endFloatingDrag();
    if (!_dragMoved) {
      // 纯点击：不查询几何（此刻可能正在展开/收起，窗口矩形与本地坐标可能不同步）。
      if (mounted) setState(() => _dragging = false);
      return;
    }
    final geo = await ConversionService.floatingWindowGeometry();
    if (!mounted) return;
    setState(() {
      _dragging = false;
      if (geo != null) {
        _dotPos = _expanded
            ? geo.window.topLeft + _dotLocal
            : geo.window.topLeft;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final dot = _Dot(
      size: _dotSize,
      dragging: _dragging,
      hovering: _hoveringDot,
      dragActive: _dragActive,
      onPointerDown: _onDotPointerDown,
      onPointerMove: _onDotPointerMove,
      onPointerUp: _onDotPointerUp,
      onPointerCancel: (_) => _onDotPointerUp(),
      onHoverChange: (hover) => setState(() => _hoveringDot = hover),
      onTap: _onDotTap,
      onFiles: _openWithFiles,
      onDragActive: (active) => setState(() => _dragActive = active),
    );

    if (!_expanded) {
      return dot;
    }

    return Stack(
      children: [
        Positioned(
          left: _panelLocal.dx,
          top: _panelLocal.dy,
          width: _panelWidth,
          height: _panelHeight,
          child: Material(
            color: Colors.transparent,
            child: _PanelCard(
              onClose: _collapse,
              onHideMain: _hideMain,
              onRevealMain: _revealMain,
              onQuit: _quitApp,
              panel: QuickConvertPanel(
                key: ValueKey(_panelRevision),
                closable: false,
                onClose: _collapse,
                initialPath: _pendingPath,
                onInitialPathConsumed: () => _pendingPath = null,
              ),
            ),
          ),
        ),
        Positioned(
          left: _dotLocal.dx,
          top: _dotLocal.dy,
          width: _dotSize,
          height: _dotSize,
          child: dot,
        ),
      ],
    );
  }
}

class _PanelCard extends StatelessWidget {
  const _PanelCard({
    required this.onClose,
    required this.onHideMain,
    required this.onRevealMain,
    required this.onQuit,
    required this.panel,
  });

  final VoidCallback onClose;
  final VoidCallback onHideMain;
  final VoidCallback onRevealMain;
  final VoidCallback onQuit;
  final Widget panel;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '快捷转换浮窗',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '唤回主窗',
                onPressed: onRevealMain,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                color: AppColors.textSecondary,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
              TextButton.icon(
                onPressed: onHideMain,
                icon: const Icon(Icons.visibility_off_rounded, size: 15),
                label: const Text('隐藏主窗'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textSecondary,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
              TextButton.icon(
                onPressed: onQuit,
                icon: const Icon(Icons.power_settings_new_rounded, size: 15),
                label: const Text('退出'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
              IconButton(
                tooltip: '收起',
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(child: panel),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({
    required this.size,
    required this.dragging,
    required this.hovering,
    required this.dragActive,
    required this.onPointerDown,
    required this.onPointerMove,
    required this.onPointerUp,
    required this.onPointerCancel,
    required this.onHoverChange,
    required this.onTap,
    required this.onFiles,
    required this.onDragActive,
  });

  final double size;
  final bool dragging;
  final bool hovering;
  final bool dragActive;
  final void Function(PointerDownEvent) onPointerDown;
  final void Function(PointerMoveEvent) onPointerMove;
  final VoidCallback onPointerUp;
  final void Function(PointerCancelEvent) onPointerCancel;
  final ValueChanged<bool> onHoverChange;
  final VoidCallback onTap;
  final ValueChanged<List<String>> onFiles;
  final ValueChanged<bool> onDragActive;

  @override
  Widget build(BuildContext context) {
    final highlight = hovering || dragActive;
    final body = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.primary,
            const Color(0xFF5B8CFF),
          ],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: highlight ? 0.75 : 0.35),
          width: 1.5,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.bolt_rounded,
              color: Colors.white,
              size: size * 0.42,
            ),
            if (dragActive)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '松手转换',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.92),
                    fontSize: 9,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    final gesture = MouseRegion(
      onEnter: (_) => onHoverChange(true),
      onExit: (_) => onHoverChange(false),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: onPointerDown,
        onPointerMove: onPointerMove,
        onPointerUp: (_) => onPointerUp(),
        onPointerCancel: onPointerCancel,
        child: GestureDetector(
          onTap: onTap,
          child: body,
        ),
      ),
    );

    if (!ConversionService.isDesktop) return gesture;

    return DropTarget(
      onDragEntered: (_) => onDragActive(true),
      onDragExited: (_) => onDragActive(false),
      onDragDone: (details) {
        onDragActive(false);
        final paths = details.files
            .map((f) => f.path)
            .where((p) => p.isNotEmpty)
            .toList();
        onFiles(paths);
      },
      child: gesture,
    );
  }
}
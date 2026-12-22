import 'dart:math' as math;

import 'package:converter_core/converter_core.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../controller/converter_controller.dart';
import '../services/conversion_service.dart';
import '../theme.dart';
import '../ui_helpers.dart';

/// 独立引擎浮窗内的快捷转换小圆窗。
///
/// 由 macOS 原生侧为它单独创建一个非激活面板 + FlutterEngine（入口
/// `quickConvertWindowMain`），与主窗口不在同一引擎、同一 isolate，
/// 主窗口关闭/退出后浮窗仍常驻；点击 / 拖入文件也不会激活应用、
/// 不会把主窗口带到最前面。
///
/// 收起时窗口与圆点同尺寸（72×72），拖动由原生直接移动整个窗口，
/// 所以圆点可以在整个桌面范围内自由移动。
///
/// 文件拖到圆点上后，窗口围绕圆点放大成透明方形：所有可转换的目标格式
/// 以气泡的形式环绕圆点排列，由用户自己点选目标后再转换（没有面板卡片）。
class QuickConvertFloatingWindow extends StatefulWidget {
  const QuickConvertFloatingWindow({super.key});

  @override
  State<QuickConvertFloatingWindow> createState() =>
      _QuickConvertFloatingWindowState();
}

/// 浮窗的状态机。
enum _Phase {
  /// 只有一个小圆点，等待拖入文件。
  dot,

  /// 文件已载入：目标格式气泡环绕圆点，等待用户选择。
  ring,

  /// 转换中：圆点外围进度环 + 状态胶囊。
  working,

  /// 转换结束（成功或失败）：状态胶囊 + 操作气泡环绕圆点。
  done,

  /// 只显示一条提示（载入失败 / ZIP 等无可用目标格式）。
  message,
}

class _QuickConvertFloatingWindowState extends State<QuickConvertFloatingWindow> {
  /// 圆点直径。
  static const double _dotSize = 72;

  /// 环绕圆点的气泡直径。
  static const double _bubble = 54;

  /// 环外侧留白（给气泡阴影留一点空间）。
  static const double _pad = 12;

  /// 环绕半径下限。
  static const double _minRadius = 110;

  /// 圆点在屏幕上的左上角（屏幕坐标：左上角原点、y 向下，逻辑像素）。
  Offset _dotPos = Offset.zero;

  /// 收起状态下圆点的停靠位置（展开贴边时圆点会被临时挪进屏幕，收起后回到这里）。
  Offset _restDotPos = Offset.zero;

  /// 当前屏幕可视区域（最近一次查询到的）。
  Rect _screen = Rect.zero;

  bool _expanded = false;

  /// 展开时：圆点在窗口内的本地坐标、窗口边长、气泡环绕半径、窗口矩形。
  Offset _dotLocal = Offset.zero;
  double _side = _dotSize;
  double _radius = _minRadius;
  Rect? _frame;

  bool _dragging = false;
  bool _dragMoved = false;
  bool _hoveringDot = false;
  bool _dragActive = false;

  _Phase _phase = _Phase.dot;
  PickedFile? _file;
  List<FileFormat> _targets = const [];
  bool _busy = false;
  double _progress = 0;
  String _stage = '';
  String? _error;
  ConversionResult? _result;
  String? _savedPath;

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
    if (!mounted || geo == null) return;
    final screen = geo.screen;
    _screen = screen;
    final pos = Offset(
      math.max(screen.left + 16, screen.right - _dotSize - 32),
      math.max(
        screen.top + 16,
        screen.top + screen.height / 2 - _dotSize / 2,
      ),
    );
    await ConversionService.setFloatingWindowFrame(
      Rect.fromLTWH(pos.dx, pos.dy, _dotSize, _dotSize),
      regions: [_circleRegion(const Offset(_dotSize / 2, _dotSize / 2), _dotSize)],
    );
    if (!mounted) return;
    setState(() {
      _dotPos = pos;
      _restDotPos = pos;
      _dotLocal = Offset.zero;
      _expanded = false;
      _side = _dotSize;
      _frame = Rect.fromLTWH(pos.dx, pos.dy, _dotSize, _dotSize);
    });
  }

  // ---------------------------------------------------------------------------
  // 几何：围绕圆点排布
  // ---------------------------------------------------------------------------

  /// 圆形可见区域（窗口内本地坐标；Windows 原生据此裁剪窗口，圆外点击穿透）。
  Map<String, double> _circleRegion(Offset center, double diameter) => {
        'x': center.dx - diameter / 2,
        'y': center.dy - diameter / 2,
        'width': diameter,
        'height': diameter,
        'radius': diameter / 2,
      };

  /// 按气泡数量计算环绕半径，保证相邻气泡不重叠。
  double _radiusFor(int count) {
    final n = math.max(count, 1);
    return math.max(_minRadius, n * (_bubble + 12) / (2 * math.pi));
  }

  /// 环绕时第 i 个气泡在窗口内的中心点。
  Offset _slotCenter(int i, int count, [double? radius]) {
    final dotCenter = _dotLocal + const Offset(_dotSize / 2, _dotSize / 2);
    final r = radius ?? _radius;
    final angle = -math.pi / 2 + 2 * math.pi * i / math.max(count, 1);
    return dotCenter + Offset(math.cos(angle), math.sin(angle)) * r;
  }

  /// 圆点当前在屏幕上的左上角。
  Offset _dotScreenPos(FloatingWindowGeometry geo) =>
      _expanded ? geo.window.topLeft + _dotLocal : geo.window.topLeft;

  /// 以圆点为中心、边长 [side] 的窗口矩形。圆点离屏幕边缘太近时，
  /// 临时把圆点（和整个环）挪进屏幕内，保证环绕的气泡完整可见；
  /// 返回窗口矩形、圆点在窗口内的本地坐标，以及挪动后圆点的屏幕位置。
  ({Rect frame, Offset dotLocal, Offset dotScreen}) _layoutAround(
    Offset dotScreen,
    double side,
  ) {
    final screen = _screen;
    var dx = dotScreen.dx;
    var dy = dotScreen.dy;
    if (screen != Rect.zero) {
      final minCx = screen.left + side / 2;
      final maxCx = screen.right - side / 2;
      final minCy = screen.top + side / 2;
      final maxCy = screen.bottom - side / 2;
      final cx = minCx <= maxCx
          ? (dx + _dotSize / 2).clamp(minCx, maxCx).toDouble()
          : (screen.left + screen.right) / 2;
      final cy = minCy <= maxCy
          ? (dy + _dotSize / 2).clamp(minCy, maxCy).toDouble()
          : (screen.top + screen.bottom) / 2;
      dx = cx - _dotSize / 2;
      dy = cy - _dotSize / 2;
    }
    final center = Offset(dx, dy) + const Offset(_dotSize / 2, _dotSize / 2);
    final left = center.dx - side / 2;
    final top = center.dy - side / 2;
    final dotLocal = Offset(
      center.dx - left - _dotSize / 2,
      center.dy - top - _dotSize / 2,
    );
    return (
      frame: Rect.fromLTWH(left, top, side, side),
      dotLocal: dotLocal,
      dotScreen: Offset(dx, dy),
    );
  }

  /// 展开状态的可见区域：圆点 + 环绕气泡（Windows 原生据此裁剪窗口）。
  List<Map<String, double>> _expandedRegions(int bubbleCount) => [
        _circleRegion(
          _dotLocal + const Offset(_dotSize / 2, _dotSize / 2),
          _dotSize,
        ),
        for (var i = 0; i < bubbleCount; i++)
          _circleRegion(_slotCenter(i, bubbleCount), _bubble),
      ];

  Future<void> _syncRegions(int bubbleCount) async {
    final frame = _frame;
    if (!_expanded || frame == null) return;
    await ConversionService.setFloatingWindowFrame(
      frame,
      regions: _expandedRegions(bubbleCount),
    );
  }

  // ---------------------------------------------------------------------------
  // 拖入文件 → 环绕展示所有目标格式，等用户自己选
  // ---------------------------------------------------------------------------

  Future<void> _openPaths(List<String> paths) async {
    if (paths.isEmpty || _phase == _Phase.working) return;
    final geo = await ConversionService.floatingWindowGeometry();
    if (!mounted) return;
    final wasExpanded = _expanded;
    if (geo != null) {
      _screen = geo.screen;
      _dotPos = _dotScreenPos(geo);
    }
    _restDotPos = wasExpanded ? _restDotPos : _dotPos;
    final path = paths.first;
    PickedFile picked;
    try {
      picked = await ConversionService.loadPath(path);
    } catch (error) {
      await _showMessage('$error');
      return;
    }
    if (!mounted) return;
    final targets = ConverterController.targetsFor(picked.format);
    if (targets.isEmpty) {
      await _showMessage(
        picked.format == FileFormat.zip
            ? 'ZIP 请回到主界面使用「解压到文件夹」'
            : '这个格式暂时没有可用的目标格式',
      );
      return;
    }

    // 环上除了目标格式气泡，末尾还有一个「主窗」气泡。
    final slots = targets.length + 1;
    final radius = _radiusFor(slots);
    final side = ((radius + _bubble / 2 + _pad) * 2).ceilToDouble();
    final layout = _layoutAround(_dotPos, side);
    setState(() {
      _expanded = true;
      _side = side;
      _radius = radius;
      _dotLocal = layout.dotLocal;
      _frame = layout.frame;
      _dotPos = layout.dotScreen;
      _phase = _Phase.ring;
      _file = picked;
      _targets = targets;
      _busy = false;
      _progress = 0;
      _stage = '';
      _error = null;
      _result = null;
      _savedPath = null;
    });
    await ConversionService.setFloatingWindowFrame(
      layout.frame,
      regions: _expandedRegions(slots),
    );
  }

  Future<void> _showMessage(String message) async {
    const side = 280.0;
    final layout = _layoutAround(_dotPos, side);
    if (!mounted) return;
    setState(() {
      _expanded = true;
      _side = side;
      _radius = _minRadius;
      _dotLocal = layout.dotLocal;
      _frame = layout.frame;
      _dotPos = layout.dotScreen;
      _phase = _Phase.message;
      _file = null;
      _targets = const [];
      _busy = false;
      _progress = 0;
      _stage = '';
      _error = message;
      _result = null;
      _savedPath = null;
    });
    await ConversionService.setFloatingWindowFrame(
      layout.frame,
      regions: _expandedRegions(1),
    );
  }

  // ---------------------------------------------------------------------------
  // 转换
  // ---------------------------------------------------------------------------

  Future<void> _convert(FileFormat target) async {
    final file = _file;
    if (file == null || _busy) return;
    setState(() {
      _busy = true;
      _phase = _Phase.working;
      _error = null;
      _progress = 0;
      _stage = '准备中…';
    });
    await _syncRegions(0);
    try {
      final job = await ConversionService.startConvert(
        file: file,
        target: target,
        onProgress: (stage, fraction) {
          if (!mounted) return;
          setState(() {
            _stage = stage;
            _progress = fraction;
          });
        },
      );
      final result = await job.done;
      String? saved;
      if (!mounted) return;
      try {
        saved = await ConversionService.saveResult(
          bytes: result.bytes,
          fileName: result.suggestedFileName,
          sourcePath: file.path,
        );
      } catch (_) {
        saved = null;
      }
      if (!mounted) return;
      setState(() {
        _result = result;
        _savedPath = saved;
        _busy = false;
        _progress = 1;
        _phase = _Phase.done;
      });
      await _syncRegions(_actions().length);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _busy = false;
        _phase = _Phase.done;
      });
      await _syncRegions(_actions().length);
    }
  }

  /// 回到环形菜单，让用户换一个目标格式。
  Future<void> _backToRing() async {
    if (_file == null) return;
    setState(() {
      _phase = _Phase.ring;
      _result = null;
      _savedPath = null;
      _error = null;
      _progress = 0;
      _stage = '';
    });
    await _syncRegions(_targets.length + 1);
  }

  /// 收起回圆点并清空当前文件。
  Future<void> _reset() async {
    final dotPos = _restDotPos;
    final rect = Rect.fromLTWH(dotPos.dx, dotPos.dy, _dotSize, _dotSize);
    setState(() {
      _dotPos = dotPos;
      _expanded = false;
      _side = _dotSize;
      _dotLocal = Offset.zero;
      _frame = rect;
      _phase = _Phase.dot;
      _file = null;
      _targets = const [];
      _busy = false;
      _progress = 0;
      _stage = '';
      _error = null;
      _result = null;
      _savedPath = null;
    });
    await ConversionService.setFloatingWindowFrame(
      rect,
      regions: [_circleRegion(const Offset(_dotSize / 2, _dotSize / 2), _dotSize)],
    );
  }

  /// 收起浮窗并唤醒主窗口。
  Future<void> _revealMain() async {
    await _reset();
    await ConversionService.revealMainWindow();
  }

  void _onDotTap() {
    // 拖动结束时 Flutter 看到的仍是一次“原地点击”（窗口跟着鼠标走，本地坐标没变），
    // 用这个标记吞掉它；标记在下一次按下时清零。
    if (_dragMoved) return;
    // 展开时点圆点收起；折叠时点圆点唤醒整个应用的主窗口。
    if (_expanded) {
      _reset();
    } else {
      _revealMain();
    }
  }

  // ---------------------------------------------------------------------------
  // 拖动圆点：原生跟随鼠标移动整个窗口（本地指针坐标不参与计算，
  // 避免窗口跟随鼠标后本地坐标不变的问题）。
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
      // 纯点击：不查询几何（此刻可能正在收起，窗口矩形与本地坐标可能不同步）。
      if (mounted) setState(() => _dragging = false);
      return;
    }
    final geo = await ConversionService.floatingWindowGeometry();
    if (!mounted) return;
    setState(() {
      _dragging = false;
      if (geo != null) {
        _frame = geo.window;
        _dotPos = _expanded
            ? geo.window.topLeft + _dotLocal
            : geo.window.topLeft;
        _restDotPos = _dotPos;
      }
    });
  }

  // ---------------------------------------------------------------------------
  // 结果页的操作气泡
  // ---------------------------------------------------------------------------

  List<_Action> _actions() {
    final result = _result;
    if (result == null) {
      // 转换失败：换格式 / 再转一个
      return [
        _Action(Icons.swap_horiz_rounded, '换格式', _backToRing),
        _Action(Icons.refresh_rounded, '再转', _reset),
        _Action(Icons.web_asset_rounded, '主窗', _revealMain),
      ];
    }
    final saved = _savedPath;
    if (saved == null) {
      return [
        _Action(Icons.swap_horiz_rounded, '换格式', _backToRing),
        _Action(Icons.refresh_rounded, '再转', _reset),
        _Action(Icons.web_asset_rounded, '主窗', _revealMain),
      ];
    }
    return [
      _Action(Icons.open_in_new_rounded, '打开', () => ConversionService.openFile(saved),
          primary: true),
      _Action(Icons.folder_open_rounded, '文件夹',
          () => ConversionService.revealInFolder(saved)),
      _Action(Icons.swap_horiz_rounded, '换格式', _backToRing),
      _Action(Icons.refresh_rounded, '再转', _reset),
      _Action(Icons.web_asset_rounded, '主窗', _revealMain),
    ];
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final dot = _buildDot();
    final Widget body;
    if (!_expanded) {
      body = SizedBox(
        width: _dotSize,
        height: _dotSize,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              width: _dotSize,
              height: _dotSize,
              child: dot,
            ),
          ],
        ),
      );
    } else {
      body = SizedBox(
        width: _side,
        height: _side,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ..._buildPhaseLayer(),
            Positioned(
              left: _dotLocal.dx,
              top: _dotLocal.dy,
              width: _dotSize,
              height: _dotSize,
              child: dot,
            ),
            if (_phase == _Phase.working) _buildProgressRing(),
          ],
        ),
      );
    }

    if (!ConversionService.isDesktop) return body;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragActive = true),
      onDragExited: (_) => setState(() => _dragActive = false),
      onDragDone: (details) {
        setState(() => _dragActive = false);
        final paths = details.files
            .map((f) => f.path)
            .where((p) => p.isNotEmpty)
            .toList();
        _openPaths(paths);
      },
      child: body,
    );
  }

  Widget _buildDot() {
    final file = _file;
    IconData? icon;
    String? label;
    if (file != null) {
      final visual = FormatVisual.of(file.format);
      icon = visual.icon;
      label = file.format.extension.toUpperCase();
    }
    Widget? badge;
    if (_phase == _Phase.done && _result != null) {
      badge = Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: AppColors.success,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: const Icon(Icons.check_rounded, size: 13, color: Colors.white),
      );
    }
    return _Dot(
      size: _dotSize,
      dragging: _dragging,
      hovering: _hoveringDot,
      dragActive: _dragActive && !_expanded,
      icon: icon,
      label: label,
      brand: file == null,
      badge: badge,
      onPointerDown: _onDotPointerDown,
      onPointerMove: _onDotPointerMove,
      onPointerUp: _onDotPointerUp,
      onPointerCancel: (_) => _onDotPointerUp(),
      onHoverChange: (hover) => setState(() => _hoveringDot = hover),
      onTap: _onDotTap,
    );
  }

  List<Widget> _buildPhaseLayer() {
    switch (_phase) {
      case _Phase.dot:
        return const [];
      case _Phase.ring:
        final count = _targets.length;
        final slots = count + 1;
        return [
          for (var i = 0; i < count; i++)
            _positionAt(
              _slotCenter(i, slots),
              _TargetBubble(
                format: _targets[i],
                onTap: _busy ? null : () => _convert(_targets[i]),
              ),
            ),
          _positionAt(
            _slotCenter(count, slots),
            _ActionBubble(
              action: _Action(Icons.web_asset_rounded, '主窗', _revealMain),
            ),
          ),
          if (_file != null) _pillBelowDot(_fileNamePill(_file!.name)),
        ];
      case _Phase.working:
        final pct = _progress > 0 ? ' ${(_progress * 100).round()}%' : '';
        final text = '${_stage.isEmpty ? '转换中…' : _stage}$pct';
        return [
          _pillAboveDot(
            _StatusPill(
              icon: Icons.auto_awesome_rounded,
              text: text,
              foreground: AppColors.primary,
              background: AppColors.primary.withValues(alpha: 0.12),
            ),
          ),
        ];
      case _Phase.done:
        final actions = _actions();
        return [
          for (var i = 0; i < actions.length; i++)
            _positionAt(
              _slotCenter(i, actions.length),
              _ActionBubble(action: actions[i]),
            ),
          _pillAboveDot(_donePill()),
        ];
      case _Phase.message:
        return [
          _positionAt(
            _slotCenter(0, 1),
            _ActionBubble(
              action: _Action(Icons.web_asset_rounded, '主窗', _revealMain),
            ),
          ),
          _pillAboveDot(_messagePill(_error ?? '')),
        ];
    }
  }

  Widget _positionAt(Offset center, Widget child) {
    return Positioned(
      left: center.dx - _bubble / 2,
      top: center.dy - _bubble / 2,
      width: _bubble,
      height: _bubble,
      child: child,
    );
  }

  Widget _pillAboveDot(Widget child) {
    // 胶囊底边在圆点顶边上方 8px。
    final bottom = _side - _dotLocal.dy + 8;
    return Positioned(
      left: math.max(4, _dotLocal.dx + _dotSize / 2 - 125),
      width: math.min(250, _side - 8),
      bottom: bottom,
      child: Center(child: child),
    );
  }

  Widget _pillBelowDot(Widget child) {
    return Positioned(
      left: math.max(4, _dotLocal.dx + _dotSize / 2 - 125),
      width: math.min(250, _side - 8),
      top: _dotLocal.dy + _dotSize + 8,
      child: Center(child: child),
    );
  }

  Widget _buildProgressRing() {
    return Positioned(
      left: _dotLocal.dx - 9,
      top: _dotLocal.dy - 9,
      width: _dotSize + 18,
      height: _dotSize + 18,
      child: IgnorePointer(
        child: CircularProgressIndicator(
          value: _progress <= 0 ? null : _progress.clamp(0.0, 1.0).toDouble(),
          strokeWidth: 4,
          color: AppColors.primary,
          backgroundColor: AppColors.primary.withValues(alpha: 0.15),
        ),
      ),
    );
  }

  Widget _fileNamePill(String name) => _StatusPill(
        icon: Icons.description_outlined,
        text: name,
        foreground: AppColors.textPrimary,
        background: AppColors.surface,
        bordered: true,
      );

  Widget _donePill() {
    if (_result != null) {
      return _StatusPill(
        icon: Icons.check_circle_rounded,
        text:
            '已转为 ${_result!.suggestedFileName} · ${formatBytes(_result!.bytes.length)}',
        foreground: AppColors.success,
        background: AppColors.successBg,
      );
    }
    return _messagePill('转换失败：${_error ?? ''}');
  }

  Widget _messagePill(String text) => _StatusPill(
        icon: Icons.error_outline_rounded,
        text: text,
        foreground: AppColors.danger,
        background: AppColors.dangerBg,
      );
}

// -----------------------------------------------------------------------------
// 小部件
// -----------------------------------------------------------------------------

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.icon,
    required this.text,
    required this.foreground,
    required this.background,
    this.bordered = false,
  });

  final IconData icon;
  final String text;
  final Color foreground;
  final Color background;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: bordered ? AppColors.border : Colors.transparent),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foreground),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 环绕圆点的目标格式气泡：点击即按该目标格式转换。
class _TargetBubble extends StatelessWidget {
  const _TargetBubble({required this.format, required this.onTap});

  final FileFormat format;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final visual = FormatVisual.of(format);
    return Tooltip(
      message: format.label,
      child: Material(
        color: AppColors.surface,
        shape: CircleBorder(side: BorderSide(color: AppColors.border)),
        elevation: 3,
        shadowColor: Colors.black.withValues(alpha: 0.25),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 54,
            height: 54,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(visual.icon, size: 18, color: visual.color),
                const SizedBox(height: 2),
                Text(
                  format.extension.toUpperCase(),
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Action {
  const _Action(this.icon, this.label, this.onTap, {this.primary = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;
}

/// 转换结束后环绕圆点的操作气泡（打开 / 文件夹 / 换格式 / 再转）。
class _ActionBubble extends StatelessWidget {
  const _ActionBubble({required this.action});

  final _Action action;

  @override
  Widget build(BuildContext context) {
    final fg = action.primary ? Colors.white : AppColors.textPrimary;
    final bg = action.primary ? AppColors.primary : AppColors.surface;
    return Tooltip(
      message: action.label,
      child: Material(
        color: bg,
        shape: CircleBorder(
          side: BorderSide(
            color: action.primary ? AppColors.primary : AppColors.border,
          ),
        ),
        elevation: 3,
        shadowColor: Colors.black.withValues(alpha: 0.25),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: action.onTap,
          child: SizedBox(
            width: 54,
            height: 54,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(action.icon, size: 18, color: fg),
                const SizedBox(height: 2),
                Text(
                  action.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 常驻桌面的小圆点（浮窗本体）。
class _Dot extends StatelessWidget {
  const _Dot({
    required this.size,
    required this.dragging,
    required this.hovering,
    required this.dragActive,
    required this.icon,
    required this.label,
    required this.badge,
    this.brand = false,
    required this.onPointerDown,
    required this.onPointerMove,
    required this.onPointerUp,
    required this.onPointerCancel,
    required this.onHoverChange,
    required this.onTap,
  });

  final double size;
  final bool dragging;
  final bool hovering;
  final bool dragActive;
  final IconData? icon;
  final String? label;
  final Widget? badge;

  /// 闲置态：直接显示应用品牌图标（与 Dock 图标 / 主窗口 logo 一致）。
  final bool brand;
  final void Function(PointerDownEvent) onPointerDown;
  final void Function(PointerMoveEvent) onPointerMove;
  final VoidCallback onPointerUp;
  final void Function(PointerCancelEvent) onPointerCancel;
  final ValueChanged<bool> onHoverChange;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final highlight = hovering || dragActive;
    if (brand) {
      // 闲置态：保持圆形样式（无外围阴影），内部图标与主窗口 logo / 应用图标统一：
      // 白底 + 蓝色 Flutter 标志。
      return MouseRegion(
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
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: highlight ? 0.55 : 0.28),
                  width: 1.5,
                ),
              ),
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FlutterLogo(
                      size: size * 0.56,
                      style: FlutterLogoStyle.markOnly,
                    ),
                    if (dragActive)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '松开选择',
                          style: TextStyle(
                            color: AppColors.primary,
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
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
              icon ?? Icons.bolt_rounded,
              color: Colors.white,
              size: label != null ? size * 0.30 : size * 0.42,
            ),
            if (label != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  label!,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            if (dragActive)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '松开选择',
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

    if (badge == null) return gesture;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        gesture,
        Positioned(right: 2, bottom: 2, child: badge!),
      ],
    );
  }
}
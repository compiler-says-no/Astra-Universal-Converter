import 'dart:math' as math;

import 'package:converter_core/converter_core.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../controller/converter_controller.dart';
import '../services/conversion_service.dart';
import '../theme.dart';
import '../ui_helpers.dart';

/// 快捷转换的状态与流程，供对话框弹层和桌面常驻浮窗复用。
///
/// 不依赖具体容器尺寸：交给外层决定面板卡片宽度，内部只按可用宽度排布。
class QuickConvertPanel extends StatefulWidget {
  const QuickConvertPanel({
    super.key,
    this.compact = false,
    this.closable = false,
    this.onClose,
    this.initialPath,
    this.onInitialPathConsumed,
  });

  /// 紧凑模式：去掉外层卡片标题栏与内边距，便于嵌入小浮窗。
  final bool compact;

  /// 是否显示关闭按钮。
  final bool closable;

  final VoidCallback? onClose;

  /// 初始要载入的文件路径（例如拖到浮窗圆点上时传入）。
  final String? initialPath;

  /// [initialPath] 已被本面板消费后的回调。
  final VoidCallback? onInitialPathConsumed;

  @override
  State<QuickConvertPanel> createState() => _QuickConvertPanelState();
}

class _QuickConvertPanelState extends State<QuickConvertPanel> {
  PickedFile? _file;
  List<FileFormat> _targets = const [];
  bool _busy = false;
  double _progress = 0;
  String _stage = '';
  String? _error;
  ConversionResult? _result;
  String? _savedPath;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialPath;
    if (initial != null && initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.onInitialPathConsumed?.call();
        _acceptPath(initial);
      });
    }
  }

  Future<void> _pick() async {
    if (_busy) return;
    try {
      final picked = await ConversionService.pickFile();
      if (picked == null) return;
      _load(picked);
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  /// 载入文件后只展示可转换的目标格式（环形菜单），由用户自己点选目标，
  /// 不自动挑选、不自动转换。
  Future<void> _acceptPath(String path) async {
    if (_busy) return;
    try {
      final picked = await ConversionService.loadPath(path);
      _load(picked);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    }
  }

  void _load(PickedFile picked) {
    setState(() {
      _file = picked;
      _targets = ConverterController.targetsFor(picked.format);
      _error = null;
      _result = null;
      _savedPath = null;
      _progress = 0;
      _stage = '';
    });
  }

  void _reset() {
    setState(() {
      _file = null;
      _targets = const [];
      _error = null;
      _result = null;
      _savedPath = null;
      _progress = 0;
      _stage = '';
    });
  }

  Future<void> _convert(FileFormat target) async {
    final file = _file;
    if (file == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
      _stage = '准备中…';
    });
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
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.compact) ...[
          Row(
            children: [
              Icon(Icons.bolt_rounded, size: 20, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '快捷转换',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (widget.closable)
                IconButton(
                  tooltip: '关闭',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Flexible(child: _body()),
      ],
    );

    if (!ConversionService.isDesktop) return content;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        for (final file in details.files) {
          if (file.path.isNotEmpty) {
            _acceptPath(file.path);
            break;
          }
        }
      },
      child: content,
    );
  }

  Widget _body() {
    final file = _file;
    if (file == null) {
      return InkWell(
        onTap: _busy ? null : _pick,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 220),
          decoration: BoxDecoration(
            color: _dragging
                ? AppColors.primary.withValues(alpha: 0.08)
                : AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _dragging ? AppColors.primary : AppColors.border,
              width: _dragging ? 1.8 : 1.2,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.upload_file_rounded, size: 36, color: AppColors.primary),
              const SizedBox(height: 12),
              Text(
                ConversionService.isDesktop ? '把文件拖到这里，或点击选择' : '点击选择要转换的文件',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '文件只在本机处理，不会上传',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: AppColors.danger),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (_result != null) return _resultView(file);
    if (_targets.isEmpty) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _fileHeader(file),
          const SizedBox(height: 20),
          Text(
            file.format == FileFormat.zip
                ? 'ZIP 请回到主界面使用「解压到文件夹」。'
                : '这个格式暂时没有可用的目标格式。',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _reset,
            icon: const Icon(Icons.swap_horiz_rounded, size: 17),
            label: const Text('更换文件'),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _fileHeader(file),
        const SizedBox(height: 8),
        SizedBox(
          height: 300,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final center = Offset(constraints.maxWidth / 2, constraints.maxHeight / 2);
              final radius = math.min(constraints.maxWidth, constraints.maxHeight) * 0.34;
              final count = _targets.length;
              const bubble = 68.0;
              return Stack(
                children: [
                  for (var i = 0; i < count; i++)
                    Positioned(
                      left: center.dx +
                          math.cos(-math.pi / 2 + 2 * math.pi * i / count) * radius -
                          bubble / 2,
                      top: center.dy +
                          math.sin(-math.pi / 2 + 2 * math.pi * i / count) * radius -
                          bubble / 2,
                      child: _formatBubble(_targets[i]),
                    ),
                  Positioned(
                    left: center.dx - 58,
                    top: center.dy - 58,
                    child: Container(
                      width: 116,
                      height: 116,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceAlt,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_busy) ...[
                            SizedBox(
                              width: 34,
                              height: 34,
                              child: CircularProgressIndicator(
                                value: _progress <= 0 ? null : _progress,
                                strokeWidth: 3,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Text(
                                _stage.isEmpty ? '转换中…' : _stage,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                          ] else ...[
                            Icon(Icons.ads_click_rounded, size: 24, color: AppColors.primary),
                            const SizedBox(height: 6),
                            Text(
                              '选择目标格式',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AppColors.danger),
            ),
          ),
        Text(
          '点击环形菜单中的格式立即转换，结果默认保存在源文件旁。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _fileHeader(PickedFile file) {
    final visual = FormatVisual.of(file.format);
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: visual.color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(visual.icon, color: visual.color, size: 20),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                file.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                '${file.format.label} · ${formatBytes(file.size)}',
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        TextButton(
          onPressed: _busy ? null : _pick,
          child: const Text('更换'),
        ),
      ],
    );
  }

  Widget _formatBubble(FileFormat format) {
    final visual = FormatVisual.of(format);
    return Tooltip(
      message: format.label,
      child: Material(
        color: AppColors.surface,
        shape: CircleBorder(side: BorderSide(color: AppColors.border)),
        elevation: 2,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _busy ? null : () => _convert(format),
          child: SizedBox(
            width: 68,
            height: 68,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(visual.icon, size: 20, color: visual.color),
                const SizedBox(height: 4),
                Text(
                  format.extension.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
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

  Widget _resultView(PickedFile file) {
    final result = _result!;
    final saved = _savedPath;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_circle_rounded, size: 44, color: AppColors.success),
        const SizedBox(height: 10),
        Text(
          '转换完成',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '${result.suggestedFileName} · ${formatBytes(result.bytes.length)}',
          style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
        ),
        if (saved != null) ...[
          const SizedBox(height: 8),
          Text(
            saved,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
        ],
        if (result.warnings.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.warningBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final warning in result.warnings)
                  Text(
                    '· $warning',
                    style: TextStyle(fontSize: 11.5, color: AppColors.warning),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          children: [
            if (saved != null)
              FilledButton.icon(
                onPressed: () => ConversionService.openFile(saved),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text('打开文件'),
              ),
            if (saved != null && ConversionService.isDesktop)
              OutlinedButton.icon(
                onPressed: () => ConversionService.revealInFolder(saved),
                icon: const Icon(Icons.folder_open_rounded, size: 17),
                label: const Text('在文件夹中显示'),
              ),
            if (_targets.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  _result = null;
                  _savedPath = null;
                  _progress = 0;
                  _stage = '';
                }),
                icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                label: const Text('换个格式'),
              ),
            OutlinedButton.icon(
              onPressed: _reset,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('再转一个'),
            ),
          ],
        ),
        if (file.format == FileFormat.zip) const SizedBox(height: 8),
      ],
    );
  }
}

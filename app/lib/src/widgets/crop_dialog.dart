import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../theme.dart';

/// 图片裁剪对话框：拖动四个滑块调整裁剪范围，实时预览裁剪框。
class CropDialog extends StatefulWidget {
  const CropDialog({
    super.key,
    required this.imageBytes,
    this.initial = const ImageCrop(),
  });

  final Uint8List imageBytes;
  final ImageCrop initial;

  @override
  State<CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<CropDialog> {
  late ImageCrop _crop;
  int? _width;
  int? _height;

  @override
  void initState() {
    super.initState();
    _crop = widget.initial.normalized();
    final decoded = img.decodeImage(widget.imageBytes);
    if (decoded != null) {
      _width = decoded.width;
      _height = decoded.height;
    }
  }

  void _update({double? left, double? top, double? right, double? bottom}) {
    setState(() {
      _crop = ImageCrop(
        left: left ?? _crop.left,
        top: top ?? _crop.top,
        right: right ?? _crop.right,
        bottom: bottom ?? _crop.bottom,
      ).normalized();
    });
  }

  void _applyRatio(double? ratio) {
    if (ratio == null) {
      setState(() => _crop = const ImageCrop());
      return;
    }
    final width = _width ?? 1;
    final height = _height ?? 1;
    // 以当前中心为准，在图片内取最大指定比例区域。
    final cx = (_crop.left + _crop.right) / 2;
    final cy = (_crop.top + _crop.bottom) / 2;
    final maxWidth = (cx * 2).clamp(0.01, (1 - cx) * 2);
    final maxHeight = (cy * 2).clamp(0.01, (1 - cy) * 2);
    var cropWidth = maxWidth;
    var cropHeight = cropWidth * width / (ratio * height);
    if (cropHeight > maxHeight) {
      cropHeight = maxHeight;
      cropWidth = cropHeight * ratio * height / width;
    }
    setState(() {
      _crop = ImageCrop(
        left: (cx - cropWidth / 2).clamp(0.0, 1.0),
        right: (cx + cropWidth / 2).clamp(0.0, 1.0),
        top: (cy - cropHeight / 2).clamp(0.0, 1.0),
        bottom: (cy + cropHeight / 2).clamp(0.0, 1.0),
      ).normalized();
    });
  }

  @override
  Widget build(BuildContext context) {
    final imageWidth = _width ?? 4;
    final imageHeight = _height ?? 3;
    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '裁剪图片',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  const maxHeight = 280.0;
                  final maxWidth = constraints.maxWidth;
                  final scale = (maxWidth / imageWidth) < (maxHeight / imageHeight)
                      ? maxWidth / imageWidth
                      : maxHeight / imageHeight;
                  final displayWidth = imageWidth * scale;
                  final displayHeight = imageHeight * scale;
                  return Center(
                    child: SizedBox(
                      width: displayWidth,
                      height: displayHeight,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(widget.imageBytes, fit: BoxFit.fill),
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _CropOverlayPainter(_crop),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in const [
                    (null, '原图'),
                    (1.0, '1:1'),
                    (4 / 3, '4:3'),
                    (16 / 9, '16:9'),
                    (3 / 4, '3:4'),
                    (9 / 16, '9:16'),
                  ])
                    ActionChip(
                      label: Text(option.$2),
                      onPressed: () => _applyRatio(option.$1),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              _slider('左', _crop.left, 0, _crop.right - 0.01,
                  (value) => _update(left: value)),
              _slider('上', _crop.top, 0, _crop.bottom - 0.01,
                  (value) => _update(top: value)),
              _slider('右', _crop.right, _crop.left + 0.01, 1,
                  (value) => _update(right: value)),
              _slider('下', _crop.bottom, _crop.top + 0.01, 1,
                  (value) => _update(bottom: value)),
              const SizedBox(height: 6),
              Text(
                '保留区域：左 ${(_crop.left * 100).round()}% · 上 ${(_crop.top * 100).round()}%'
                ' · 右 ${(_crop.right * 100).round()}% · 下 ${(_crop.bottom * 100).round()}%',
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => setState(() => _crop = const ImageCrop()),
                    child: const Text('重置'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(_crop),
                    child: const Text('应用裁剪'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    final safeMin = min.clamp(0.0, 0.99);
    final safeMax = max.clamp(safeMin + 0.01, 1.0);
    return Row(
      children: [
        SizedBox(
          width: 28,
          child: Text(label,
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(safeMin, safeMax),
            min: safeMin,
            max: safeMax,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 38,
          child: Text(
            '${(value * 100).round()}%',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  _CropOverlayPainter(this.crop);

  final ImageCrop crop;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTRB(
      crop.left * size.width,
      crop.top * size.height,
      crop.right * size.width,
      crop.bottom * size.height,
    );
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.45);
    canvas.drawRect(Rect.fromLTRB(0, 0, size.width, rect.top), dim);
    canvas.drawRect(Rect.fromLTRB(0, rect.bottom, size.width, size.height), dim);
    canvas.drawRect(Rect.fromLTRB(0, rect.top, rect.left, rect.bottom), dim);
    canvas.drawRect(Rect.fromLTRB(rect.right, rect.top, size.width, rect.bottom), dim);
    final border = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    canvas.drawRect(rect, border);
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 0.8;
    for (var i = 1; i < 3; i++) {
      final x = rect.left + rect.width * i / 3;
      final y = rect.top + rect.height * i / 3;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), grid);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), grid);
    }
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) =>
      oldDelegate.crop != crop;
}

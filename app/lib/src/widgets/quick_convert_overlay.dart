import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'quick_convert_panel.dart';

/// 唤起快捷转换对话框弹层（沿用主窗口内弹层的旧入口）。
Future<void> showQuickConvertOverlay(BuildContext context) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '快捷转换',
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (context, animation, secondaryAnimation) =>
        const QuickConvertDialog(),
  );
}

/// 主窗口内的快捷转换弹层卡片，内容复用 [QuickConvertPanel]。
class QuickConvertDialog extends StatefulWidget {
  const QuickConvertDialog({super.key});

  @override
  State<QuickConvertDialog> createState() => _QuickConvertDialogState();
}

class _QuickConvertDialogState extends State<QuickConvertDialog> {
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        final cardWidth = math.min(560.0, maxWidth - 32);
        final cardHeight = math.min(640.0, maxHeight - 32);
        return Center(
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: cardWidth,
              height: cardHeight,
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: AppColors.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 30,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: QuickConvertPanel(
                closable: true,
                onClose: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        );
      },
    );
  }
}

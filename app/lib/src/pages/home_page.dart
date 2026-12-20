import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../controller/converter_controller.dart';
import '../services/conversion_service.dart';
import '../services/history_store.dart';
import '../theme.dart';
import '../ui_helpers.dart';
import '../widgets/common.dart';
import '../widgets/crop_dialog.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});

  final ConverterController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return DropTarget(
      enable: ConversionService.isDesktop,
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) async {
        setState(() => _dragging = false);
        final paths = details.files
            .map((file) => file.path)
            .where((path) => path.isNotEmpty)
            .toList();
        if (paths.isNotEmpty) {
          await controller.acceptPaths(paths);
        }
      },
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 760;
              return SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: wide ? 40 : 20,
                  vertical: wide ? 34 : 24,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _header(wide),
                        const SizedBox(height: 26),
                        if (ConversionService.isDesktop) ...[
                          _watchCard(),
                          const SizedBox(height: 16),
                        ],
                        if (controller.isEmpty)
                          _dropCard(wide)
                        else ...[
                          _filesCard(wide),
                          const SizedBox(height: 16),
                          _targetCard(wide),
                        ],
                        if (controller.notice != null) ...[
                          const SizedBox(height: 16),
                          _noticeCard(controller.notice!),
                        ],
                        if (controller.busy) ...[
                          const SizedBox(height: 16),
                          _busyCard(),
                        ],
                        if (controller.error != null) ...[
                          const SizedBox(height: 16),
                          _errorCard(controller.error!),
                        ],
                        if (controller.hasResult) ...[
                          const SizedBox(height: 16),
                          _resultCard(wide),
                        ],
                        const SizedBox(height: 34),
                        _historySection(wide),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _header(bool wide) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '文件转换',
                style: TextStyle(
                  fontSize: wide ? 28 : 23,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Office、EPUB、字幕、图片与文本格式互转，全程在本机完成。',
                style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.successBg,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off_rounded, size: 14, color: AppColors.success),
              SizedBox(width: 6),
              Text(
                '离线可用',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.success,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _watchCard() {
    final controller = widget.controller;
    final folder = controller.watchFolder;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(
            controller.watching
                ? Icons.folder_special_rounded
                : Icons.folder_outlined,
            size: 18,
            color: controller.watching ? AppColors.success : AppColors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              folder == null
                  ? '监控文件夹：选择文件夹后，新文件落入即自动按当前目标格式转换'
                  : '监控文件夹：$folder${controller.watching ? '（监控中，目标：${controller.target?.label ?? '自动'}）' : '（已暂停）'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: controller.pickWatchFolder,
            child: Text(folder == null ? '选择文件夹' : '更换'),
          ),
          if (folder != null)
            TextButton(
              onPressed: controller.toggleWatch,
              child: Text(controller.watching ? '停止监控' : '开始监控'),
            ),
        ],
      ),
    );
  }

  Future<void> _extractZip() async {
    final folder = await widget.controller.extractZip();
    if (!mounted) return;
    if (folder != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已解压到：$folder')),
      );
    }
  }

  Widget _dropCard(bool wide) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          color: _dragging ? AppColors.primary.withValues(alpha: 0.04) : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: DashedRoundedBorder(
          color: _dragging ? AppColors.primary : AppColors.border,
          radius: 16,
          strokeWidth: _dragging ? 1.8 : 1.3,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: widget.controller.busy ? null : widget.controller.pickFile,
            child: SizedBox(
              height: wide ? 244 : 228,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [AppColors.primary, Color(0xFF72A0FF)],
                          ),
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.22),
                              blurRadius: 18,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.upload_file_rounded,
                          color: Colors.white,
                          size: 32,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        wide ? '把文件拖到这里，或点击选择' : '选择要转换的文件',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Office · EPUB · 字幕 · 图片 · 文本与表格\n全程离线，文件不会上传',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textSecondary,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 18),
                      OutlinedButton.icon(
                        onPressed: widget.controller.pickFile,
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: const Text('选择文件'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filesCard(bool wide) {
    if (!widget.controller.isBatch) return _fileCard(wide);
    final controller = widget.controller;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SectionTitle(
                  '待转换文件',
                  subtitle: '共 ${controller.items.length} 个，可拖拽排序，最多 3 路并行转换',
                ),
              ),
              TextButton.icon(
                onPressed: controller.busy ? null : controller.pickFiles,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('添加'),
              ),
              IconButton(
                tooltip: '清空列表',
                onPressed: controller.busy ? null : controller.reset,
                icon: const Icon(Icons.delete_sweep_outlined, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: controller.items.length,
            onReorder: controller.reorderItem,
            itemBuilder: (context, index) {
              final item = controller.items[index];
              return KeyedSubtree(
                key: ObjectKey(item),
                child: _queueRow(item, index),
              );
            },
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _queueRow(ConversionItem item, int index) {
    final visual = FormatVisual.of(item.format);
    final controller = widget.controller;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          if (!controller.busy)
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          FormatBadge(icon: visual.icon, color: visual.color, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _queueSubtitle(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: item.status == ConversionStatus.failed
                        ? AppColors.danger
                        : AppColors.textSecondary,
                  ),
                ),
                if (item.status == ConversionStatus.converting) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: item.progress <= 0 ? null : item.progress,
                      minHeight: 4,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          _statusChip(item),
          if (!controller.busy) ...[
            IconButton(
              tooltip: '上移',
              onPressed: index == 0 ? null : () => controller.moveItem(item, -1),
              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              tooltip: '下移',
              onPressed: index == controller.items.length - 1
                  ? null
                  : () => controller.moveItem(item, 1),
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              tooltip: '移除',
              onPressed: () => controller.removeItem(item),
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ],
        ],
      ),
    );
  }

  String _queueSubtitle(ConversionItem item) {
    final target = item.target;
    final arrow = target == null ? '不支持所选目标' : '→ ${target.label}';
    switch (item.status) {
      case ConversionStatus.failed:
        return item.error ?? '转换失败';
      case ConversionStatus.canceled:
        return '已取消';
      case ConversionStatus.done:
        final bytes = item.result?.bytes.length ?? 0;
        return '$arrow · ${formatBytes(bytes)}';
      case ConversionStatus.converting:
        return '$arrow · ${item.stage}';
      case ConversionStatus.pending:
        return '${item.format.label} $arrow';
    }
  }

  Widget _statusChip(ConversionItem item) {
    final (label, color, background) = switch (item.status) {
      ConversionStatus.pending => (
          item.target == null ? '不支持' : '待转换',
          item.target == null ? AppColors.danger : AppColors.textSecondary,
          item.target == null ? AppColors.dangerBg : AppColors.background,
        ),
      ConversionStatus.converting => (
          '转换中',
          AppColors.primary,
          AppColors.primary.withValues(alpha: 0.08),
        ),
      ConversionStatus.done => ('完成', AppColors.success, AppColors.successBg),
      ConversionStatus.failed => ('失败', AppColors.danger, AppColors.dangerBg),
      ConversionStatus.canceled => ('已取消', AppColors.warning, AppColors.warningBg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _noticeCard(String message) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 13, 8, 13),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded,
              size: 17, color: AppColors.warning),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.warning,
              ),
            ),
          ),
          IconButton(
            onPressed: widget.controller.clearNotice,
            icon: Icon(Icons.close_rounded,
                size: 17, color: AppColors.warning),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _fileCard(bool wide) {
    final file = widget.controller.file!;
    final visual = FormatVisual.of(file.format);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 18),
      child: Row(
        children: [
          FormatBadge(icon: visual.icon, color: visual.color, size: 50),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  '${file.format.label} · ${formatBytes(file.size)}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (wide)
            TextButton(
              onPressed: widget.controller.replaceFile,
              child: const Text('更换'),
            ),
          IconButton(
            tooltip: '移除文件',
            onPressed: widget.controller.reset,
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _zipCard() {
    final item = widget.controller.items.first;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle(
            '解压压缩包',
            subtitle: '${item.name} · ${formatBytes(item.size)}',
          ),
          const SizedBox(height: 12),
          Text(
            'ZIP 内的文件将解压到所选文件夹；路径已做越界清洗，单文件上限 200 MB。',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _extractZip,
            icon: const Icon(Icons.folder_zip_rounded, size: 18),
            label: const Text('解压到文件夹…'),
          ),
        ],
      ),
    );
  }

  Widget _targetCard(bool wide) {
    final controller = widget.controller;
    if (controller.items.length == 1 &&
        controller.items.first.format == FileFormat.zip) {
      return _zipCard();
    }
    final targets = controller.availableTargets;
    final target = controller.target;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle(
            '转换为',
            subtitle: controller.isBatch
                ? '仅显示所有文件都支持的目标格式'
                : '仅显示当前格式支持的目标格式',
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final format in targets)
                _TargetTile(
                  format: format,
                  selected: format == target,
                  onTap: () => controller.chooseTarget(format),
                ),
            ],
          ),
          if (target == FileFormat.pdf) ...[
            const SizedBox(height: 20),
            Row(
              children: [
                const Text(
                  '页面尺寸',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 12),
                SegmentedButton<PdfPageSize>(
                  showSelectedIcon: false,
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    textStyle: WidgetStateProperty.all(
                      const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  segments: const [
                    ButtonSegment(value: PdfPageSize.a4, label: Text('A4')),
                    ButtonSegment(value: PdfPageSize.letter, label: Text('Letter')),
                  ],
                  selected: {controller.pdfPageSize},
                  onSelectionChanged: (values) {
                    controller.setPdfPageSize(values.first);
                  },
                ),
              ],
            ),
          ],
          if (target != null && target.isImage) ...[
            const SizedBox(height: 20),
            _imageOptions(target),
          ],
          const SizedBox(height: 22),
          if (wide)
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline_rounded,
                          size: 14, color: AppColors.textSecondary),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '文件不会离开设备，转换在后台离线执行',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  onPressed: controller.busy || target == null
                      ? null
                      : controller.convert,
                  icon: const Icon(Icons.bolt_rounded, size: 19),
                  label: Text(
                    target == null
                        ? '不可转换'
                        : (controller.isBatch ? '开始批量转换' : '开始转换'),
                  ),
                ),
              ],
            )
          else ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    controller.busy || target == null ? null : controller.convert,
                icon: const Icon(Icons.bolt_rounded, size: 19),
                label: Text(controller.isBatch ? '开始批量转换' : '开始转换'),
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Text(
                '文件不会离开设备，转换在后台离线执行',
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _imageOptions(FileFormat target) {
    final controller = widget.controller;
    final lossy = target == FileFormat.jpg || target == FileFormat.webp;
    final crop = controller.imageCrop;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SizedBox(
              width: 76,
              child: Text(
                '预设',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            DropdownButton<String>(
              value: null,
              hint: Text(
                '选择预设快速套用',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
              underline: const SizedBox.shrink(),
              style: TextStyle(fontSize: 13, color: AppColors.textPrimary),
              items: [
                for (final preset in controller.presets)
                  DropdownMenuItem(
                    value: preset.name,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(preset.name),
                        if (preset.builtIn)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Text(
                              '内置',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
              onChanged: (name) {
                if (name == null) return;
                final preset = controller.presets
                    .where((item) => item.name == name)
                    .firstOrNull;
                if (preset != null) controller.applyPreset(preset);
              },
            ),
            const Spacer(),
            TextButton(
              onPressed: _savePresetDialog,
              child: const Text('保存预设'),
            ),
            TextButton(
              onPressed: _importPresets,
              child: const Text('导入'),
            ),
            TextButton(
              onPressed: _exportPresets,
              child: const Text('导出'),
            ),
          ],
        ),
        Row(
          children: [
            const SizedBox(
              width: 76,
              child: Text(
                '长边上限',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            DropdownButton<int>(
              value: controller.imageMaxDimension,
              underline: const SizedBox.shrink(),
              style: TextStyle(fontSize: 13, color: AppColors.textPrimary),
              items: const [
                DropdownMenuItem(value: 0, child: Text('保持原始尺寸')),
                DropdownMenuItem(value: 4096, child: Text('4096 px')),
                DropdownMenuItem(value: 2560, child: Text('2560 px')),
                DropdownMenuItem(value: 1920, child: Text('1920 px')),
                DropdownMenuItem(value: 1280, child: Text('1280 px')),
                DropdownMenuItem(value: 800, child: Text('800 px')),
              ],
              onChanged: (value) {
                if (value != null) controller.setImageMaxDimension(value);
              },
            ),
          ],
        ),
        if (lossy) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              const SizedBox(
                width: 76,
                child: Text(
                  '输出质量',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              Expanded(
                child: Slider(
                  value: controller.imageQuality.toDouble(),
                  min: 40,
                  max: 100,
                  divisions: 12,
                  label: '${controller.imageQuality}',
                  onChanged: (value) =>
                      controller.setImageQuality(value.round()),
                ),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '${controller.imageQuality}',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            const SizedBox(
              width: 76,
              child: Text(
                '裁剪 / 灰度',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _openCropDialog,
              icon: const Icon(Icons.crop_rounded, size: 16),
              label: Text(crop.isFull ? '裁剪' : '已裁剪（点击修改）'),
            ),
            const SizedBox(width: 12),
            FilterChip(
              label: const Text('灰度'),
              selected: controller.imageGrayscale,
              onSelected: controller.setImageGrayscale,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '动图只保留第一帧；JPEG 会将透明区域合成到白色背景。'
          '预设可导入/导出为 JSON 文件，方便备份或分享。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Future<void> _openCropDialog() async {
    final file = widget.controller.file;
    if (file == null) return;
    final result = await showDialog<ImageCrop>(
      context: context,
      builder: (context) => CropDialog(
        imageBytes: file.bytes,
        initial: widget.controller.imageCrop,
      ),
    );
    if (result != null) widget.controller.setImageCrop(result);
  }

  Future<void> _savePresetDialog() async {
    final nameController = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('保存为预设'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '预设名称',
            hintText: '例如：公众号封面',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(nameController.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (name == null || name.trim().isEmpty) return;
    await widget.controller.saveCurrentAsPreset(name);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已保存预设：${name.trim()}')),
    );
  }

  Future<void> _importPresets() async {
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: '选择预设 JSON 文件',
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (files.isEmpty) return;
      final bytes = await files.first.readAsBytes();
      final count = await widget.controller.importPresetsJson(utf8.decode(bytes));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入 $count 个预设')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入失败：$error')),
      );
    }
  }

  Future<void> _exportPresets() async {
    try {
      final json = widget.controller.exportPresetsJson();
      final bytes = Uint8List.fromList(utf8.encode(json));
      if (ConversionService.isDesktop) {
        final uri = await FilePicker.saveFile(
          dialogTitle: '导出预设',
          fileName: 'astra-presets.json',
          bytes: bytes,
          mimeType: 'application/json',
        );
        if (uri == null) return;
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('预设已导出')),
        );
      } else {
        final folder = await ConversionService.documentsFolderPath();
        final path = p.join(folder, 'astra-presets.json');
        await File(path).writeAsBytes(bytes, flush: true);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('预设已导出：$path')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$error')),
      );
    }
  }

  Widget _busyCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.controller.statusText,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: widget.controller.cancel,
                child: const Text('取消'),
              ),
            ],
          ),
          if (widget.controller.isBatch) ...[
            const SizedBox(height: 4),
            Text(
              '已完成 ${widget.controller.completedCount}/${widget.controller.items.length}',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: widget.controller.overallProgress <= 0
                  ? null
                  : widget.controller.overallProgress,
              minHeight: 5,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '大文件或生成 PDF 时可能需要几秒钟，请保持应用在前台。',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(String message) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 10, 16),
      decoration: BoxDecoration(
        color: AppColors.dangerBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, color: AppColors.danger, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: AppColors.danger,
              ),
            ),
          ),
          IconButton(
            onPressed: widget.controller.clearError,
            icon: Icon(Icons.close_rounded, size: 18, color: AppColors.danger),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _resultCard(bool wide) {
    final controller = widget.controller;
    if (controller.isBatch) return _batchResultCard(wide);
    final result = controller.result!;
    final saved = controller.savedPath;

    return AppCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.successBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.check_rounded, color: AppColors.success, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '转换完成',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${result.suggestedFileName} · ${formatBytes(result.bytes.length)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: controller.reset,
                child: const Text('再转一个'),
              ),
            ],
          ),
          if (result.warnings.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.warningBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final warning in result.warnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.info_outline_rounded,
                              size: 14,
                              color: AppColors.warning,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              warning,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.5,
                                color: AppColors.warning,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (saved != null) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline_rounded,
                      size: 15, color: AppColors.success),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      saved,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: () => _save(saveAs: false),
                icon: const Icon(Icons.save_alt_rounded, size: 18),
                label: Text(saved == null ? '保存到源文件旁' : '再次保存'),
              ),
              OutlinedButton.icon(
                onPressed: () => _save(saveAs: true),
                icon: const Icon(Icons.drive_file_move_outline, size: 18),
                label: const Text('另存为…'),
              ),
              if (saved != null)
                Builder(
                  builder: (buttonContext) => OutlinedButton.icon(
                    onPressed: () {
                      final box = buttonContext.findRenderObject() as RenderBox?;
                      final origin = box == null
                          ? Rect.zero
                          : box.localToGlobal(Offset.zero) & box.size;
                      controller.share(origin);
                    },
                    icon: const Icon(Icons.ios_share_rounded, size: 17),
                    label: const Text('分享'),
                  ),
                ),
              if (saved != null)
                OutlinedButton.icon(
                  onPressed: () => controller.openItem(controller.items.first),
                  icon: const Icon(Icons.open_in_new_rounded, size: 17),
                  label: const Text('打开文件'),
                ),
              if (saved != null && ConversionService.isDesktop)
                OutlinedButton.icon(
                  onPressed: controller.reveal,
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  label: const Text('在文件夹中显示'),
                ),
            ],
          ),
          if (!wide) ...[
            const SizedBox(height: 12),
            Text(
              '移动端保存到应用文档目录，可通过「分享」发送到其他应用。',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _batchResultCard(bool wide) {
    final controller = widget.controller;
    final done = controller.items
        .where((item) => item.status == ConversionStatus.done)
        .length;
    final failed = controller.items
        .where((item) => item.status == ConversionStatus.failed)
        .length;
    final canceled = controller.items
        .where((item) => item.status == ConversionStatus.canceled)
        .length;
    final folder = controller.savedFolder;

    return AppCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.successBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.done_all_rounded,
                    color: AppColors.success, size: 22),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '批量转换结束',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '成功 $done · 失败 $failed'
                      '${canceled > 0 ? ' · 取消 $canceled' : ''}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: controller.reset,
                child: const Text('再转一批'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          for (final item in controller.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Icon(
                    switch (item.status) {
                      ConversionStatus.done => Icons.check_circle_rounded,
                      ConversionStatus.failed => Icons.error_rounded,
                      ConversionStatus.canceled => Icons.cancel_rounded,
                      _ => Icons.hourglass_empty_rounded,
                    },
                    size: 16,
                    color: switch (item.status) {
                      ConversionStatus.done => AppColors.success,
                      ConversionStatus.failed => AppColors.danger,
                      ConversionStatus.canceled => AppColors.warning,
                      _ => AppColors.textSecondary,
                    },
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  Text(
                    switch (item.status) {
                      ConversionStatus.done =>
                        formatBytes(item.result?.bytes.length ?? 0),
                      ConversionStatus.failed => '失败',
                      ConversionStatus.canceled => '已取消',
                      _ => '未完成',
                    },
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          if (folder != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                folder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
          SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: done == 0 ? null : () => _saveAll(saveAs: false),
                icon: const Icon(Icons.save_alt_rounded, size: 18),
                label: Text(folder == null ? '保存全部到源文件旁' : '重新保存全部'),
              ),
              OutlinedButton.icon(
                onPressed: done == 0 ? null : () => _saveAll(saveAs: true),
                icon: const Icon(Icons.drive_file_move_outline, size: 18),
                label: const Text('另存到文件夹…'),
              ),
              if (folder != null && ConversionService.isDesktop)
                OutlinedButton.icon(
                  onPressed: () => ConversionService.revealInFolder(folder),
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  label: const Text('打开文件夹'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _saveAll({bool saveAs = false}) async {
    final folder = await widget.controller.saveAll(saveAs: saveAs);
    if (!mounted || folder == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已保存到：$folder'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _save({bool saveAs = false}) async {
    final path = await widget.controller.save(saveAs: saveAs);
    if (!mounted) return;
    if (path != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已保存：$path'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Widget _historySection(bool wide) {
    final history = widget.controller.history;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle(
          '最近转换',
          subtitle: '记录仅保存在本机',
        ),
        const SizedBox(height: 14),
        if (history.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 30),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Center(
              child: Text(
                '还没有转换记录，选择文件开始第一次转换。',
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
              ),
            ),
          )
        else
          Column(
            children: [
              for (final entry in history.take(20))
                _HistoryRow(
                  entry: entry,
                  wide: wide,
                  onOpen: () => widget.controller.openHistory(entry),
                  onOpenWithOther: () =>
                      widget.controller.openHistoryWithOther(entry),
                  onReconvert: () => widget.controller.reconvert(entry),
                  onDelete: () => widget.controller.removeHistory(entry),
                  onReveal: () => ConversionService.revealInFolder(entry.outputPath),
                ),
            ],
          ),
      ],
    );
  }
}

class _TargetTile extends StatelessWidget {
  const _TargetTile({
    required this.format,
    required this.selected,
    required this.onTap,
  });

  final FileFormat format;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final visual = FormatVisual.of(format);
    return Material(
      color: selected
          ? AppColors.primary.withValues(alpha: 0.06)
          : AppColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 126,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.border,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(visual.icon, size: 19, color: visual.color),
                  const Spacer(),
                  if (selected)
                    Icon(Icons.check_circle_rounded,
                        size: 16, color: AppColors.primary),
                ],
              ),
              SizedBox(height: 10),
              Text(
                format.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 3),
              Text(
                format.extension.toUpperCase(),
                style: TextStyle(
                  fontSize: 10.5,
                  color: AppColors.textSecondary,
                  letterSpacing: 0.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.wide,
    required this.onOpen,
    required this.onOpenWithOther,
    required this.onReconvert,
    required this.onDelete,
    required this.onReveal,
  });

  final HistoryEntry entry;
  final bool wide;
  final VoidCallback onOpen;
  final VoidCallback onOpenWithOther;
  final VoidCallback onReconvert;
  final VoidCallback onDelete;
  final VoidCallback onReveal;

  @override
  Widget build(BuildContext context) {
    final source = entry.sourceFormat;
    final target = entry.targetFormat;
    final visual = FormatVisual.of(target);
    final exists = File(entry.outputPath).existsSync();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          _HistoryThumb(
            path: entry.outputPath,
            format: target,
            icon: visual.icon,
            color: visual.color,
            exists: exists,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.sourceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '${source.extension.toUpperCase()} → ${target.extension.toUpperCase()}'
                  ' · ${formatBytes(entry.outputBytes)}'
                  '${exists ? '' : ' · 文件已移动或删除'}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: exists ? AppColors.textSecondary : AppColors.danger,
                  ),
                ),
              ],
            ),
          ),
          if (wide)
            Text(
              formatTime(entry.createdAt),
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          IconButton(
            tooltip: '再转一次',
            onPressed: onReconvert,
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
          IconButton(
            tooltip: '用其他应用打开',
            onPressed: exists ? onOpenWithOther : null,
            icon: const Icon(Icons.launch_rounded, size: 18),
          ),
          IconButton(
            tooltip: '打开文件',
            onPressed: exists ? onOpen : null,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
          ),
          IconButton(
            tooltip: '在文件夹中显示',
            onPressed: exists ? onReveal : null,
            icon: const Icon(Icons.folder_open_rounded, size: 18),
          ),
          IconButton(
            tooltip: '删除记录',
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}

/// 历史记录缩略图：图片直接读取，PDF 渲染首页，其他格式显示格式图标。
class _HistoryThumb extends StatelessWidget {
  const _HistoryThumb({
    required this.path,
    required this.format,
    required this.icon,
    required this.color,
    required this.exists,
  });

  final String path;
  final FileFormat format;
  final IconData icon;
  final Color color;
  final bool exists;

  @override
  Widget build(BuildContext context) {
    Widget fallback() => FormatBadge(icon: icon, color: color, size: 38);
    if (!exists) return fallback();
    if (format.isImage) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Image.file(
          File(path),
          width: 38,
          height: 38,
          fit: BoxFit.cover,
          cacheWidth: 96,
          errorBuilder: (_, _, _) => fallback(),
        ),
      );
    }
    if (format == FileFormat.pdf) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: FutureBuilder<Uint8List>(
          future: _pdfThumb(path),
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              return Image.memory(
                snapshot.data!,
                width: 38,
                height: 38,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              );
            }
            return fallback();
          },
        ),
      );
    }
    return fallback();
  }

  static final Map<String, Future<Uint8List>> _cache = {};

  static Future<Uint8List> _pdfThumb(String path) {
    return _cache.putIfAbsent(path, () async {
      final bytes = await File(path).readAsBytes();
      return ConversionService.renderPdfPage(bytes, index: 0, width: 120);
    });
  }
}

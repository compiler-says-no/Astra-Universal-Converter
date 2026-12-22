import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../services/conversion_service.dart';
import '../theme.dart';
import '../ui_helpers.dart';
import '../widgets/common.dart';
import '../widgets/text_toolbox.dart';

class EncodingPage extends StatefulWidget {
  const EncodingPage({super.key});

  @override
  State<EncodingPage> createState() => _EncodingPageState();
}

class _EncodingPageState extends State<EncodingPage> {
  static const _auto = '自动识别';

  String? _fileName;
  Uint8List? _bytes;
  String _source = _auto;
  String _target = 'UTF-8';
  String _preview = '';
  String _detected = '';
  bool _busy = false;
  String? _error;
  String? _savedPath;
  int _mode = 0;

  Future<void> _pick() async {
    if (_busy) return;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择文本文件',
        type: FileType.custom,
        allowedExtensions: const [
          'txt',
          'csv',
          'md',
          'markdown',
          'html',
          'htm',
          'json',
          'xml',
          'srt',
          'vtt',
          'ass',
          'log',
        ],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        setState(() => _error = '文件内容为空。');
        return;
      }
      final detected = TextEncodingConverter.detect(bytes);
      if (!mounted) return;
      setState(() {
        _fileName = file.name;
        _bytes = bytes;
        _source = _auto;
        _detected = detected;
        _error = null;
        _savedPath = null;
        _preview = _buildPreview(bytes, null);
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  String _buildPreview(Uint8List bytes, String? source) {
    final text = TextEncodingConverter.decode(
      bytes,
      encoding: source == _auto || source == null ? null : source,
    );
    final normalized = text.replaceAll('\r\n', '\n');
    if (normalized.length <= 1600) return normalized;
    return '${normalized.substring(0, 1600)}\n…';
  }

  void _changeSource(String value) {
    setState(() {
      _source = value;
      _error = null;
      if (_bytes != null) {
        try {
          _preview = _buildPreview(_bytes!, value);
        } on FormatException catch (error) {
          _error = error.message;
          _preview = '';
        }
      }
    });
  }

  Future<void> _convert() async {
    final bytes = _bytes;
    if (bytes == null || _fileName == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _savedPath = null;
    });
    try {
      final output = TextEncodingConverter.convert(
        bytes,
        target: _target,
        source: _source == _auto ? null : _source,
      );
      final extension = p.extension(_fileName!).isEmpty ? '.txt' : p.extension(_fileName!);
      final stem = p.basenameWithoutExtension(_fileName!);
      final label = _target.replaceAll(' ', '');
      final path = await ConversionService.saveResult(
        bytes: output,
        fileName: '$stem-$label$extension',
      );
      if (!mounted) return;
      setState(() => _savedPath = path);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
                  Text(
                    '文本编码',
                    style: TextStyle(
                      fontSize: wide ? 28 : 23,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '解决乱码：在 UTF-8、UTF-16 与 GBK 之间转换，全程本地完成。',
                    style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 20),
                  _modeSwitch(),
                  const SizedBox(height: 20),
                  if (_mode == 0) ...[
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_bytes == null)
                          InkWell(
                            onTap: _pick,
                            borderRadius: BorderRadius.circular(12),
                            child: DashedRoundedBorder(
                              color: AppColors.border,
                              radius: 12,
                              child: SizedBox(
                                height: 150,
                                width: double.infinity,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.text_snippet_rounded,
                                        size: 30, color: AppColors.primary),
                                    SizedBox(height: 10),
                                    Text(
                                      '选择文本文件',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      'TXT · CSV · MD · HTML · SRT · JSON · 日志',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          _fileSummary(),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: _encodingDropdown(
                                label: '原编码',
                                value: _source,
                                items: [_auto, ...TextEncodingConverter.encodings],
                                onChanged: _busy ? null : _changeSource,
                              ),
                            ),
                            Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: Icon(Icons.arrow_forward_rounded,
                                  size: 18, color: AppColors.textSecondary),
                            ),
                            Expanded(
                              child: _encodingDropdown(
                                label: '目标编码',
                                value: _target,
                                items: TextEncodingConverter.encodings,
                                onChanged: _busy
                                    ? null
                                    : (value) => setState(() => _target = value),
                              ),
                            ),
                          ],
                        ),
                        if (_bytes != null) ...[
                          const SizedBox(height: 18),
                          Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(maxHeight: 220),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppColors.background,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                _preview.isEmpty ? '（解码结果为空）' : _preview,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  height: 1.6,
                                  fontFamily: 'Menlo',
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _source == _auto
                                ? '自动识别为：$_detected'
                                : '当前按 $_source 解码，可在上方切换',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'GBK 无法表示的字符会明确报错，不会静默替换成问号。',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                              FilledButton.icon(
                                onPressed: _busy ? null : _convert,
                                icon: const Icon(Icons.swap_horiz_rounded, size: 19),
                                label: Text(_busy ? '转换中…' : '转换编码'),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    _errorCard(_error!),
                  ],
                  if (_savedPath != null) ...[
                    const SizedBox(height: 16),
                    _resultCard(_savedPath!),
                  ],
                  const SizedBox(height: 20),
                  Text(
                    '支持 UTF-8、UTF-8（带 BOM）、UTF-16 LE/BE、GBK。'
                    'Big5 与 Shift-JIS 暂未内置，遇到时会提示改用其他工具。',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                  ] else
                    const TextToolbox(),
                  const SizedBox(height: 34),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _modeSwitch() {
    Widget pill(int index, IconData icon, String label) {
      final selected = _mode == index;
      return Expanded(
        child: InkWell(
          onTap: () {
            if (_mode == index) return;
            setState(() {
              _mode = index;
              _error = null;
            });
          },
          borderRadius: BorderRadius.circular(10),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            decoration: BoxDecoration(
              color: selected ? AppColors.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: selected ? Colors.white : AppColors.textSecondary),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected ? Colors.white : AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          pill(0, Icons.swap_horiz_rounded, '文件编码转换'),
          pill(1, Icons.build_circle_outlined, '文本工具箱'),
        ],
      ),
    );
  }

  Widget _fileSummary() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.text_snippet_rounded, size: 20, color: AppColors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _fileName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                Text(
                  formatBytes(_bytes?.length ?? 0),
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
      ),
    );
  }

  Widget _encodingDropdown({
    required String label,
    required String value,
    required List<String> items,
    required ValueChanged<String>? onChanged,
  }) {
    return DropdownButtonFormField<String>(
      key: ValueKey('$label-$value'),
      initialValue: value,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: items
          .map((item) => DropdownMenuItem(value: item, child: Text(item)))
          .toList(),
      onChanged: onChanged == null ? null : (item) => onChanged(item!),
    );
  }

  Widget _errorCard(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.dangerBg,
        borderRadius: BorderRadius.circular(12),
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
              style: TextStyle(fontSize: 12.5, height: 1.55, color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultCard(String path) {
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, color: AppColors.success, size: 20),
              SizedBox(width: 8),
              Text('编码转换完成', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 10),
          Text(path, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            children: [
              Builder(
                builder: (buttonContext) => OutlinedButton.icon(
                  onPressed: () {
                    final box = buttonContext.findRenderObject() as RenderBox?;
                    final origin = box == null
                        ? Rect.zero
                        : box.localToGlobal(Offset.zero) & box.size;
                    ConversionService.shareFile(path, origin: origin);
                  },
                  icon: const Icon(Icons.ios_share_rounded, size: 17),
                  label: const Text('分享'),
                ),
              ),
              if (ConversionService.isDesktop)
                OutlinedButton.icon(
                  onPressed: () => ConversionService.revealInFolder(path),
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  label: const Text('在文件夹中显示'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

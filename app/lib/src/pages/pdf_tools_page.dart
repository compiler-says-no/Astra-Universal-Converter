import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../services/conversion_service.dart';
import '../theme.dart';
import '../ui_helpers.dart';
import '../widgets/common.dart';

enum _PdfMode { merge, split, extract, rotate, a3ToA4, imageToPdf, pdfToImage, compress, encrypt, decrypt }

enum _SplitMode { everyPage, everyN, equalParts, ranges }

class PdfToolsPage extends StatefulWidget {
  const PdfToolsPage({super.key});

  @override
  State<PdfToolsPage> createState() => _PdfToolsPageState();
}

class _PdfToolsPageState extends State<PdfToolsPage> {
  _PdfMode _mode = _PdfMode.merge;
  final List<PickedFile> _files = [];
  final _rangesController = TextEditingController();
  final _pagesController = TextEditingController();
  final _passwordController = TextEditingController();
  final _ownerPasswordController = TextEditingController();
  final _splitNController = TextEditingController(text: '2');
  final _partsController = TextEditingController(text: '2');
  final Map<int, Future<Uint8List>> _pagePreviews = {};
  _SplitMode _splitMode = _SplitMode.everyPage;
  int _degrees = 90;
  bool _rotateAll = true;
  /// 图片转 PDF 的页面尺寸：0 = A4，1 = Letter，2 = 图片原始尺寸。
  int _imagePageMode = 0;
  /// PDF 转图片格式：0 = PNG，1 = JPG。
  int _pdfImageFormat = 0;
  bool _busy = false;
  String? _error;
  String? _savedPath;
  int? _pageCount;

  bool get _nativePdfSupported => Platform.isMacOS;

  bool get _renderSupported =>
      Platform.isMacOS ||
      Platform.isIOS ||
      Platform.isAndroid ||
      Platform.isWindows;

  @override
  void dispose() {
    _rangesController.dispose();
    _pagesController.dispose();
    _passwordController.dispose();
    _ownerPasswordController.dispose();
    _splitNController.dispose();
    _partsController.dispose();
    super.dispose();
  }

  void _setMode(_PdfMode mode) {
    if (_busy) return;
    setState(() {
      // 图片与 PDF 输入不能混用，切换类型时清空已选文件。
      if ((mode == _PdfMode.imageToPdf) !=
          (_mode == _PdfMode.imageToPdf)) {
        _files.clear();
        _pageCount = null;
        _pagePreviews.clear();
      }
      _mode = mode;
      _error = null;
      _savedPath = null;
    });
  }

  Future<void> _pickFiles() async {
    if (_busy) return;
    try {
      final picked = _mode == _PdfMode.imageToPdf
          ? await ConversionService.pickImages()
          : await ConversionService.pickPdfs();
      if (picked.isEmpty) return;
      setState(() {
        _error = null;
        _savedPath = null;
        _pagePreviews.clear();
        if (_mode == _PdfMode.merge || _mode == _PdfMode.imageToPdf) {
          for (final file in picked) {
            final exists = _files.any(
              (item) => item.name == file.name && item.size == file.size,
            );
            if (!exists) _files.add(file);
          }
        } else {
          _files
            ..clear()
            ..add(picked.first);
          _pageCount = _readPageCount(picked.first);
        }
      });
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  int? _readPageCount(PickedFile file) {
    try {
      return PdfTools.pageCount(file.bytes);
    } catch (_) {
      return null;
    }
  }

  Future<void> _run() async {
    if (_busy) return;
    if (_files.isEmpty) {
      setState(() => _error =
          _mode == _PdfMode.imageToPdf ? '请先选择图片。' : '请先选择 PDF 文件。');
      return;
    }
    final problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _savedPath = null;
    });
    try {
      final (Uint8List bytes, String fileName) = await _produce();
      final path = await ConversionService.saveResult(
        bytes: bytes,
        fileName: fileName,
        sourcePath: _files.isEmpty ? null : _files.first.path,
      );
      if (!mounted) return;
      setState(() => _savedPath = path);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<(Uint8List, String)> _produce() async {
    final first = _files.first;
    final stem = p.basenameWithoutExtension(first.name);
    switch (_mode) {
      case _PdfMode.merge:
        return (
          PdfTools.merge(_files.map((file) => file.bytes).toList()),
          '合并结果.pdf',
        );
      case _PdfMode.split:
        return _split();
      case _PdfMode.extract:
        return (
          PdfTools.extract(first.bytes, _parseRanges(_rangesController.text)),
          '$stem-提取页面.pdf',
        );
      case _PdfMode.rotate:
        return (
          PdfTools.rotate(
            first.bytes,
            pages: _rotateAll ? const {} : _parsePageSet(_pagesController.text),
            degrees: _degrees,
          ),
          '$stem-旋转.pdf',
        );
      case _PdfMode.a3ToA4:
        return (
          await ConversionService.convertA3ToA4(first.bytes),
          '$stem-A4.pdf',
        );
      case _PdfMode.imageToPdf:
        return (
          await ConversionService.imagesToPdf(
            _files,
            pageSize: _imagePageMode == 1 ? PdfPageSize.letter : PdfPageSize.a4,
            fitToPage: _imagePageMode != 2,
          ),
          _files.length == 1 ? '$stem.pdf' : '图片合成.pdf',
        );
      case _PdfMode.pdfToImage:
        final result = await ConversionService.pdfToImages(
          first,
          target: _pdfImageFormat == 0 ? FileFormat.png : FileFormat.jpg,
        );
        return (result.bytes, result.suggestedFileName);
      case _PdfMode.compress:
        return (
          await ConversionService.compressPdf(first.bytes),
          '$stem-压缩.pdf',
        );
      case _PdfMode.encrypt:
        final userPassword = _passwordController.text;
        final owner = _ownerPasswordController.text.isEmpty
            ? userPassword
            : _ownerPasswordController.text;
        return (
          await ConversionService.encryptPdf(
            first.bytes,
            userPassword: userPassword,
            ownerPassword: owner,
          ),
          '$stem-加密.pdf',
        );
      case _PdfMode.decrypt:
        return (
          await ConversionService.decryptPdf(
            first.bytes,
            password: _passwordController.text,
          ),
          '$stem-解密.pdf',
        );
    }
  }

  String? _validate() {
    if (_mode == _PdfMode.merge && _files.length < 2) {
      return '合并至少需要两个 PDF 文件。';
    }
    if (_mode == _PdfMode.split) {
      switch (_splitMode) {
        case _SplitMode.everyPage:
          break;
        case _SplitMode.everyN:
          final n = int.tryParse(_splitNController.text.trim());
          if (n == null || n < 1) return '每份页数必须是不小于 1 的整数。';
        case _SplitMode.equalParts:
          final parts = int.tryParse(_partsController.text.trim());
          if (parts == null || parts < 1) return '拆分份数必须是不小于 1 的整数。';
          if (_pageCount != null && parts > _pageCount!) {
            return '拆分份数不能超过总页数（$_pageCount 页）。';
          }
        case _SplitMode.ranges:
          try {
            _parseRanges(_rangesController.text);
          } on FormatException catch (error) {
            return error.message;
          }
      }
    }
    if (_mode == _PdfMode.extract) {
      try {
        _parseRanges(_rangesController.text);
      } on FormatException catch (error) {
        return error.message;
      }
    }
    if (_mode == _PdfMode.pdfToImage && !_renderSupported) {
      return 'PDF 转图片当前不支持该平台。';
    }
    if (_mode == _PdfMode.rotate && !_rotateAll) {
      try {
        final pages = _parsePageSet(_pagesController.text);
        if (pages.isEmpty) return '请输入要旋转的页码，例如 1,3-5。';
      } on FormatException catch (error) {
        return error.message;
      }
    }
    if ((_mode == _PdfMode.compress ||
            _mode == _PdfMode.encrypt ||
            _mode == _PdfMode.decrypt) &&
        !_nativePdfSupported) {
      return '压缩、加密与解密当前仅在 macOS 上可用。';
    }
    if ((_mode == _PdfMode.encrypt || _mode == _PdfMode.decrypt) &&
        _passwordController.text.isEmpty) {
      return '请输入密码。';
    }
    if (_mode == _PdfMode.decrypt && _files.first.bytes.isEmpty) {
      return '无法读取这个 PDF。';
    }
    return null;
  }

  (Uint8List, String) _split() {
    final document = _files.first;
    final stem = p.basenameWithoutExtension(document.name);
    final List<Uint8List> results;
    final List<String> labels;
    switch (_splitMode) {
      case _SplitMode.everyPage:
        results = PdfTools.splitEveryPage(document.bytes);
        labels = List.generate(results.length, (index) => '第${index + 1}页');
      case _SplitMode.everyN:
        final n = int.parse(_splitNController.text.trim());
        results = PdfTools.splitEveryNPages(document.bytes, n);
        labels = List.generate(results.length, (index) => '每$n页-第${index + 1}部分');
      case _SplitMode.equalParts:
        final parts = int.parse(_partsController.text.trim());
        results = PdfTools.splitIntoParts(document.bytes, parts);
        labels = List.generate(results.length, (index) => '第${index + 1}部分');
      case _SplitMode.ranges:
        final ranges = _parseRanges(_rangesController.text);
        results = PdfTools.split(document.bytes, ranges);
        labels = ranges
            .map((range) => '第${range.start}-${range.end}页')
            .toList();
    }

    final archive = Archive();
    for (var i = 0; i < results.length; i++) {
      final label = i < labels.length ? labels[i] : '第${i + 1}部分';
      archive.addFile(ArchiveFile.bytes('$stem-$label.pdf', results[i]));
    }
    return (
      Uint8List.fromList(ZipEncoder().encode(archive)),
      '$stem-拆分结果.zip',
    );
  }

  List<PdfPageRange> _parseRanges(String value) {
    final ranges = <PdfPageRange>[];
    for (final part in value.split(RegExp(r'[,，\s]+'))) {
      if (part.trim().isEmpty) continue;
      final match = RegExp(r'^(\d+)(?:-(\d+))?$').firstMatch(part.trim());
      if (match == null) {
        throw FormatException('页码范围格式不正确：$part（示例 1-3,4,6-8）');
      }
      final start = int.parse(match.group(1)!);
      final end = match.group(2) == null ? start : int.parse(match.group(2)!);
      if (start < 1 || end < start) {
        throw FormatException('页码范围无效：$part');
      }
      ranges.add(PdfPageRange(start, end));
    }
    if (ranges.isEmpty) {
      throw const FormatException('请填写页码范围，例如 1-3,4-6。');
    }
    return ranges;
  }

  Set<int> _parsePageSet(String value) {
    final pages = <int>{};
    for (final range in _parseRanges(value)) {
      for (var page = range.start; page <= range.end; page++) {
        pages.add(page);
      }
    }
    return pages;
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
                    'PDF 工具',
                    style: TextStyle(
                      fontSize: wide ? 28 : 23,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '合并、拆分、提取页面、转图片、旋转、A3 转 A4、图片转 PDF、压缩、加密与解密都在本机完成，文件不会上传。',
                    style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 26),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _modeChip(_PdfMode.merge, '合并', Icons.merge_type_rounded),
                            _modeChip(_PdfMode.split, '拆分', Icons.call_split_rounded),
                            _modeChip(_PdfMode.extract, '提取页面', Icons.filter_list_rounded),
                            _modeChip(_PdfMode.rotate, '旋转', Icons.rotate_right_rounded),
                            _modeChip(_PdfMode.a3ToA4, 'A3 转 A4', Icons.content_cut_rounded),
                            _modeChip(_PdfMode.imageToPdf, '图片转 PDF', Icons.image_rounded),
                            _modeChip(_PdfMode.pdfToImage, 'PDF 转图片', Icons.photo_library_rounded),
                            _modeChip(_PdfMode.compress, '压缩', Icons.compress_rounded),
                            _modeChip(_PdfMode.encrypt, '加密', Icons.lock_rounded),
                            _modeChip(_PdfMode.decrypt, '解密', Icons.lock_open_rounded),
                          ],
                        ),
                        const SizedBox(height: 20),
                        _fileArea(),
                        const SizedBox(height: 18),
                        if (_mode == _PdfMode.split) _splitOptions(),
                        if (_mode == _PdfMode.extract) _extractOptions(),
                        if (_mode == _PdfMode.rotate) _rotateOptions(),
                        if (_mode == _PdfMode.imageToPdf) _imageOptions(),
                        if (_mode == _PdfMode.pdfToImage) _pdfToImageOptions(),
                        if (_mode == _PdfMode.encrypt ||
                            _mode == _PdfMode.decrypt)
                          _passwordOptions(),
                        if (_mode != _PdfMode.merge &&
                            _mode != _PdfMode.imageToPdf &&
                            _mode != _PdfMode.compress &&
                            _files.isNotEmpty &&
                            _renderSupported) ...[
                          const SizedBox(height: 18),
                          _previewSection(),
                        ],
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _mode == _PdfMode.compress
                                    ? '压缩会重新编码页面图片，适合分享；文字内容保持不变。'
                                    : _mode == _PdfMode.a3ToA4
                                        ? '按实际版面自动寻找中缝，避免切字；自动选择更清晰的 A4 纵向或横向，不重新渲染，文字仍可选择。'
                                        : _mode == _PdfMode.imageToPdf
                                            ? '每张图片一页，按选择顺序合成；图片直接嵌入 PDF，不重新渲染。'
                                            : _mode == _PdfMode.extract
                                                ? '提取后的页面会合并为一个新 PDF，按填写顺序排列，可重复选页。'
                                                : _mode == _PdfMode.pdfToImage
                                                    ? '逐页按系统渲染器栅格化；多页结果打包为 ZIP，文字将不可再选中。'
                                                    : '合并、拆分与旋转不重新编码页面内容，清晰度不变。',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _busy ? null : _run,
                              icon: const Icon(Icons.play_arrow_rounded, size: 19),
                              label: Text(_busy ? '处理中…' : '开始处理'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (_busy) ...[
                    const SizedBox(height: 16),
                    const AppCard(
                      child: Row(
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          ),
                          SizedBox(width: 12),
                          Text('正在本地处理 PDF…'),
                        ],
                      ),
                    ),
                  ],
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
                    '合并、拆分、旋转与 A3 转 A4 不支持已加密的 PDF；加密 PDF 请先用「解密」解锁。'
                    '带数字签名或结构损坏的文件会明确报错。',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 34),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _modeChip(_PdfMode mode, String label, IconData icon) {
    final selected = _mode == mode;
    return ChoiceChip(
      selected: selected,
      onSelected: _busy ? null : (_) => _setMode(mode),
      avatar: Icon(
        icon,
        size: 16,
        color: selected ? AppColors.primary : AppColors.textSecondary,
      ),
      label: Text(label),
    );
  }

  Widget _passwordOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 4),
        TextField(
          controller: _passwordController,
          enabled: !_busy,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _mode == _PdfMode.decrypt ? '打开密码' : '设置打开密码',
            isDense: true,
          ),
        ),
        if (_mode == _PdfMode.encrypt) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _ownerPasswordController,
            enabled: !_busy,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '权限密码（可选，留空则与打开密码相同）',
              isDense: true,
            ),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          '密码只在本机处理，不会上传，也不会被保存。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _previewSection() {
    final count = _pageCount ?? _readPageCount(_files.first);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '页面预览',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              count == null ? '无法读取页数' : '共 $count 页',
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (count != null)
          SizedBox(
            height: 168,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: count,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) => _previewTile(index),
            ),
          ),
      ],
    );
  }

  Widget _previewTile(int index) {
    return SizedBox(
      width: 108,
      child: Column(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              child: FutureBuilder<Uint8List>(
                future: _pagePreview(index),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        size: 20,
                        color: AppColors.textSecondary,
                      ),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    );
                  }
                  return InkWell(
                    onTap: () => _showPagePreview(index, snapshot.data!),
                    child: Image.memory(
                      snapshot.data!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '第 ${index + 1} 页',
            style: TextStyle(
              fontSize: 10.5,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Future<Uint8List> _pagePreview(int index) => _pagePreviews.putIfAbsent(
        index,
        () => ConversionService.renderPdfPage(
          _files.first.bytes,
          index: index,
          width: 360,
        ),
      );

  void _showPagePreview(int index, Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '第 ${index + 1} 页',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: InteractiveViewer(
                  child: Image.memory(bytes, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileArea() {
    final imageMode = _mode == _PdfMode.imageToPdf;
    if (_files.isEmpty) {
      return _dashedPicker(
        title: imageMode
            ? '选择图片文件（可多选）'
            : _mode == _PdfMode.merge
                ? '选择多个 PDF 文件'
                : '选择一个 PDF 文件',
        subtitle: imageMode
            ? '按选择顺序合成一个 PDF，可重复添加'
            : _mode == _PdfMode.merge
                ? '按选择顺序合并，可重复添加'
                : '用于当前 PDF 工具处理',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _files.length; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(
                  imageMode
                      ? Icons.image_rounded
                      : Icons.picture_as_pdf_rounded,
                  size: 20,
                  color: imageMode
                      ? AppColors.primary
                      : const Color(0xFFD93B30),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _files[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  formatBytes(_files[i].size),
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
                IconButton(
                  tooltip: '移除',
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            _files.removeAt(i);
                            _pageCount = null;
                            _pagePreviews.clear();
                            _savedPath = null;
                          }),
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
              ],
            ),
          ),
        if (imageMode)
          Text(
            '已选择 ${_files.length} 张图片',
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          )
        else if (_mode != _PdfMode.merge)
          Text(
            _pageCount == null ? '已选择 1 个文件' : '共 $_pageCount 页',
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickFiles,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(imageMode
              ? '继续添加图片'
              : _mode == _PdfMode.merge
                  ? '继续添加 PDF'
                  : '更换文件'),
        ),
      ],
    );
  }

  Widget _dashedPicker({required String title, required String subtitle}) {
    return InkWell(
      onTap: _busy ? null : _pickFiles,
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
              Icon(Icons.upload_file_rounded, size: 30, color: AppColors.primary),
              const SizedBox(height: 10),
              Text(
                title,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _splitOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SegmentedButton<_SplitMode>(
          showSelectedIcon: false,
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12)),
          ),
          segments: const [
            ButtonSegment(value: _SplitMode.everyPage, label: Text('每页')),
            ButtonSegment(value: _SplitMode.everyN, label: Text('每 N 页')),
            ButtonSegment(value: _SplitMode.equalParts, label: Text('等分')),
            ButtonSegment(value: _SplitMode.ranges, label: Text('页码范围')),
          ],
          selected: {_splitMode},
          onSelectionChanged: _busy
              ? null
              : (values) => setState(() => _splitMode = values.first),
        ),
        const SizedBox(height: 10),
        if (_splitMode == _SplitMode.everyPage)
          Text(
            '每一页拆成一个独立的 PDF。',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          )
        else if (_splitMode == _SplitMode.everyN)
          TextField(
            controller: _splitNController,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '每份页数',
              hintText: '例如 2（每 2 页拆一份）',
              isDense: true,
            ),
          )
        else if (_splitMode == _SplitMode.equalParts)
          TextField(
            controller: _partsController,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '拆分份数',
              hintText: '例如 3',
              helperText: _pageCount == null ? null : '当前 PDF 共 $_pageCount 页，页数尽量平均分配',
              isDense: true,
            ),
          )
        else
          TextField(
            controller: _rangesController,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: '页码范围',
              hintText: '例如 1-3,4,6-8',
              isDense: true,
            ),
          ),
        const SizedBox(height: 6),
        Text(
          '拆分结果会打包成一个 ZIP 文件。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _extractOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _rangesController,
          enabled: !_busy,
          decoration: const InputDecoration(
            labelText: '要提取的页码',
            hintText: '例如 1-3,5（按填写顺序合并为一个 PDF）',
            isDense: true,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '可重复选页；页码超出范围会明确报错。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _pdfToImageOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '图片格式',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 12),
            SegmentedButton<int>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12.5)),
              ),
              segments: const [
                ButtonSegment(value: 0, label: Text('PNG')),
                ButtonSegment(value: 1, label: Text('JPG')),
              ],
              selected: {_pdfImageFormat},
              onSelectionChanged: _busy
                  ? null
                  : (values) => setState(() => _pdfImageFormat = values.first),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _renderSupported
              ? '逐页渲染为图片；单页直接输出图片，多页自动打包为 ZIP。'
              : '当前平台不支持系统 PDF 渲染，暂不能转图片。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _rotateOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '旋转角度',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 12),
            SegmentedButton<int>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12.5)),
              ),
              segments: const [
                ButtonSegment(value: 90, label: Text('90°')),
                ButtonSegment(value: 180, label: Text('180°')),
                ButtonSegment(value: 270, label: Text('270°')),
              ],
              selected: {_degrees},
              onSelectionChanged: _busy
                  ? null
                  : (values) => setState(() => _degrees = values.first),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _rotateAll,
          onChanged: _busy ? null : (value) => setState(() => _rotateAll = value),
          title: const Text('旋转全部页面', style: TextStyle(fontSize: 13)),
        ),
        if (!_rotateAll)
          TextField(
            controller: _pagesController,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: '页码',
              hintText: '例如 1,3-5',
              isDense: true,
            ),
          ),
      ],
    );
  }

  Widget _imageOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '页面尺寸',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 12),
            SegmentedButton<int>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle:
                    WidgetStateProperty.all(const TextStyle(fontSize: 12.5)),
              ),
              segments: const [
                ButtonSegment(value: 0, label: Text('A4')),
                ButtonSegment(value: 1, label: Text('Letter')),
                ButtonSegment(value: 2, label: Text('原始尺寸')),
              ],
              selected: {_imagePageMode},
              onSelectionChanged: _busy
                  ? null
                  : (values) => setState(() => _imagePageMode = values.first),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '选择「原始尺寸」时页面与图片等大；否则等比缩放并居中，不裁切。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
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
              Text('处理完成', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            path,
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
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

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:converter_core/converter_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../services/conversion_service.dart';
import '../services/folder_watch_service.dart';
import '../services/history_store.dart';
import '../services/preset_store.dart';

enum ConversionStatus { pending, converting, done, failed, canceled }

/// 转换队列中的一项。
class ConversionItem {
  ConversionItem({
    required this.name,
    required this.bytes,
    required this.format,
    this.path,
    this.warning,
  });

  final String name;
  final Uint8List bytes;
  final FileFormat format;
  final String? path;
  final String? warning;

  FileFormat? target;
  ConversionStatus status = ConversionStatus.pending;
  double progress = 0;
  String stage = '';
  ConversionResult? result;
  String? savedPath;
  String? error;

  int get size => bytes.length;

  PickedFile toPickedFile() => PickedFile(
        name: name,
        bytes: bytes,
        format: format,
        path: path,
        warning: warning,
      );
}

class ConverterController extends ChangeNotifier {
  final List<ConversionItem> _items = [];
  FileFormat? _target;
  bool _busy = false;
  bool _cancelRequested = false;
  bool _disposed = false;
  final Map<ConversionItem, ConversionJob> _jobs = {};
  String? _error;
  String? _notice;
  String? _savedFolder;
  PdfPageSize _pdfPageSize = PdfPageSize.a4;
  int _imageQuality = 88;
  int _imageMaxDimension = 0;
  bool _imageGrayscale = false;
  ImageCrop _imageCrop = const ImageCrop();
  List<HistoryEntry> _history = [];
  List<ImagePreset> _customPresets = [];
  String _statusText = '';

  final FolderWatchService _watchService = FolderWatchService();
  String? _watchFolder;
  bool _watching = false;
  final Set<String> _watchGenerated = {};
  final Set<String> _watchInFlight = {};

  List<ConversionItem> get items => List.unmodifiable(_items);
  bool get isBatch => _items.length > 1;
  bool get isEmpty => _items.isEmpty;

  /// 兼容单文件界面：返回队列中的第一个文件。
  PickedFile? get file => _items.isEmpty ? null : _items.first.toPickedFile();

  FileFormat? get target => _target;
  bool get busy => _busy;
  String? get error => _error;
  String? get notice => _notice;
  String? get savedFolder => _savedFolder;
  ConversionResult? get result => _items.isEmpty ? null : _items.first.result;
  String? get savedPath => _items.isEmpty ? null : _items.first.savedPath;
  PdfPageSize get pdfPageSize => _pdfPageSize;
  int get imageQuality => _imageQuality;
  int get imageMaxDimension => _imageMaxDimension;
  bool get imageGrayscale => _imageGrayscale;
  ImageCrop get imageCrop => _imageCrop;
  List<HistoryEntry> get history => List.unmodifiable(_history);
  List<ImagePreset> get presets => [
        ...PresetStore.builtIns,
        ..._customPresets,
      ];
  String get statusText => _statusText;
  bool get hasResult => _items.any((item) => item.result != null);
  int get completedCount =>
      _items.where((item) => item.status == ConversionStatus.done).length;

  String? get watchFolder => _watchFolder;
  bool get watching => _watching;

  /// 单个文件在界面中可选的目标格式（PDF 额外支持系统渲染为图片）。
  static List<FileFormat> targetsFor(FileFormat format) {
    if (format == FileFormat.pdf) {
      return [FileFormat.png, FileFormat.jpg, ...format.supportedTargets];
    }
    return format.supportedTargets;
  }

  /// 队列中所有文件都支持的目标格式；没有交集时退回第一个文件的目标。
  List<FileFormat> get availableTargets {
    if (_items.isEmpty) return const [];
    var targets = targetsFor(_items.first.format).toList();
    if (_items.length > 1) {
      for (final item in _items.skip(1)) {
        final allowed = targetsFor(item.format);
        targets = targets.where(allowed.contains).toList();
      }
      if (targets.isEmpty) {
        targets = targetsFor(_items.first.format).toList();
      }
    }
    return targets;
  }

  Future<void> loadHistory() async {
    _history = await HistoryStore.load();
    _customPresets = await PresetStore.load();
    _notify();
  }

  Future<void> pickFile() => pickFiles();

  Future<void> pickFiles() async {
    if (_busy) return;
    try {
      _error = null;
      final picked = await ConversionService.pickFiles();
      if (picked.isEmpty) return;
      _addPicked(picked);
    } catch (error) {
      _error = _messageOf(error);
      _notify();
    }
  }

  /// 单文件界面里的“更换”：清空旧文件后重新选择一个。
  Future<void> replaceFile() async {
    if (_busy) return;
    try {
      final picked = await ConversionService.pickFile();
      if (picked == null) return;
      _items
        ..clear()
        ..add(_itemFromPicked(picked));
      _notice = picked.warning;
      _error = null;
      _savedFolder = null;
      _ensureTarget();
      _notify();
    } catch (error) {
      _error = _messageOf(error);
      _notify();
    }
  }

  Future<void> acceptPath(String path) => acceptPaths([path]);

  Future<void> acceptPaths(List<String> paths) async {
    if (_busy || paths.isEmpty) return;
    _error = null;
    final errors = <String>[];
    final picked = <PickedFile>[];
    for (final path in paths) {
      try {
        picked.add(await ConversionService.loadPath(path));
      } catch (error) {
        errors.add(_messageOf(error));
      }
    }
    if (picked.isEmpty) {
      _error = errors.isEmpty ? '没有可读取的文件。' : errors.first;
      _notify();
      return;
    }
    if (errors.isNotEmpty) _notice = errors.first;
    _addPicked(picked);
  }

  void _addPicked(List<PickedFile> picked) {
    for (final file in picked) {
      final duplicate = _items.any(
        (item) =>
            (file.path != null && item.path == file.path) ||
            (file.path == null && item.name == file.name),
      );
      if (duplicate) continue;
      _items.add(_itemFromPicked(file));
    }
    if (_notice == null) {
      for (final item in _items) {
        if (item.warning != null) {
          _notice = item.warning;
          break;
        }
      }
    }
    _ensureTarget();
    _notify();
  }

  ConversionItem _itemFromPicked(PickedFile file) => ConversionItem(
        name: file.name,
        bytes: file.bytes,
        format: file.format,
        path: file.path,
        warning: file.warning,
      );

  void _ensureTarget() {
    if (_items.isEmpty) {
      _target = null;
      return;
    }
    final targets = availableTargets;
    if (_target == null || !targets.contains(_target)) {
      _target = targets.isEmpty ? null : targets.first;
    }
    _assignTargets();
  }

  void _assignTargets() {
    for (final item in _items) {
      item.target = _target != null && targetsFor(item.format).contains(_target)
          ? _target
          : null;
    }
  }

  void chooseTarget(FileFormat format) {
    if (_busy) return;
    _target = format;
    _assignTargets();
    for (final item in _items) {
      item.result = null;
      item.savedPath = null;
      item.error = null;
      item.status = ConversionStatus.pending;
      item.progress = 0;
      item.stage = '';
    }
    _error = null;
    _savedFolder = null;
    _notify();
  }

  void setPdfPageSize(PdfPageSize size) {
    _pdfPageSize = size;
    _notify();
  }

  void setImageQuality(int value) {
    _imageQuality = value.clamp(1, 100);
    _notify();
  }

  void setImageMaxDimension(int value) {
    _imageMaxDimension = value.clamp(0, 16384);
    _notify();
  }

  void setImageGrayscale(bool value) {
    _imageGrayscale = value;
    _notify();
  }

  void setImageCrop(ImageCrop crop) {
    _imageCrop = crop.normalized();
    _notify();
  }

  // ---------------------------------------------------------------------------
  // 预设（图片）
  // ---------------------------------------------------------------------------

  void applyPreset(ImagePreset preset) {
    _imageQuality = preset.quality;
    _imageMaxDimension = preset.maxDimension;
    _imageGrayscale = preset.grayscale;
    _imageCrop = preset.crop;
    _notify();
  }

  Future<void> saveCurrentAsPreset(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final preset = ImagePreset(
      name: trimmed,
      quality: _imageQuality,
      maxDimension: _imageMaxDimension,
      grayscale: _imageGrayscale,
      crop: _imageCrop,
    );
    _customPresets = [
      ..._customPresets.where((item) => item.name != trimmed),
      preset,
    ];
    await PresetStore.save(_customPresets);
    _notify();
  }

  Future<void> deletePreset(ImagePreset preset) async {
    if (preset.builtIn) return;
    _customPresets =
        _customPresets.where((item) => item.name != preset.name).toList();
    await PresetStore.save(_customPresets);
    _notify();
  }

  String exportPresetsJson() => PresetStore.exportJson(_customPresets);

  Future<int> importPresetsJson(String text) async {
    final imported = PresetStore.importJson(text);
    for (final preset in imported) {
      _customPresets = [
        ..._customPresets.where((item) => item.name != preset.name),
        preset,
      ];
    }
    await PresetStore.save(_customPresets);
    _notify();
    return imported.length;
  }

  // ---------------------------------------------------------------------------
  // 转换（并行）
  // ---------------------------------------------------------------------------

  Future<void> convert() async {
    if (_items.isEmpty || _target == null || _busy) return;
    final runnable =
        _items.where((item) => item.target != null).toList(growable: false);
    if (runnable.isEmpty) {
      _error = '所选目标格式不适用于当前文件。';
      _notify();
      return;
    }

    _busy = true;
    _cancelRequested = false;
    _error = null;
    _savedFolder = null;
    _jobs.clear();
    for (final item in _items) {
      item.result = null;
      item.savedPath = null;
      item.error = null;
      item.progress = 0;
      item.stage = '';
      if (item.target == null) {
        item.status = ConversionStatus.failed;
        item.error = '该文件不支持转换为所选目标格式';
      } else {
        item.status = ConversionStatus.pending;
      }
    }
    _notify();

    final concurrency = math.min(3, runnable.length);
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        if (_cancelRequested) break;
        if (nextIndex >= runnable.length) break;
        final item = runnable[nextIndex++];
        if (_cancelRequested) break;
        item.status = ConversionStatus.converting;
        item.stage = '准备中…';
        _statusText = runnable.length > 1
            ? '正在并行转换（最多 $concurrency 路）：${item.name}'
            : '正在本地转换…';
        _notify();

        try {
          final job = await ConversionService.startConvert(
            file: item.toPickedFile(),
            target: item.target!,
            pdfPageSize: _pdfPageSize,
            imageQuality: _imageQuality,
            imageMaxDimension: _imageMaxDimension,
            imageGrayscale: _imageGrayscale,
            imageCrop: _imageCrop,
            onProgress: (stage, fraction) {
              item.stage = stage;
              item.progress = fraction;
              _notify();
            },
          );
          _jobs[item] = job;
          final converted = await job.done;
          item.result = converted;
          item.progress = 1;
          item.status = ConversionStatus.done;
        } on ConversionCancelled {
          item.status = ConversionStatus.canceled;
          item.stage = '已取消';
          break;
        } catch (error) {
          if (_cancelRequested) {
            item.status = ConversionStatus.canceled;
            item.stage = '已取消';
            break;
          }
          item.status = ConversionStatus.failed;
          item.error = _messageOf(error);
          item.stage = '';
        } finally {
          _jobs.remove(item);
        }
        _notify();
      }
    }

    await Future.wait(List.generate(concurrency, (_) => worker()));

    if (_cancelRequested) {
      for (final item in _items) {
        if (item.status == ConversionStatus.pending ||
            item.status == ConversionStatus.converting) {
          item.status = ConversionStatus.canceled;
          item.stage = '已取消';
        }
      }
    }

    _busy = false;
    _cancelRequested = false;
    _statusText = '';
    _notify();
  }

  /// 取消当前及后续未开始的转换。
  void cancel() {
    if (!_busy) return;
    _cancelRequested = true;
    for (final job in _jobs.values.toList()) {
      job.cancel();
    }
    _statusText = '正在取消…';
    _notify();
  }

  double get overallProgress {
    if (_items.isEmpty) return 0;
    return _items
            .map((item) =>
                item.status == ConversionStatus.done ? 1.0 : item.progress)
            .reduce((a, b) => a + b) /
        _items.length;
  }

  /// 队列排序（拖拽或上下移动）。
  void reorderItem(int oldIndex, int newIndex) {
    if (_busy) return;
    if (oldIndex < 0 || oldIndex >= _items.length) return;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) targetIndex -= 1;
    targetIndex = targetIndex.clamp(0, _items.length - 1);
    if (targetIndex == oldIndex) return;
    final item = _items.removeAt(oldIndex);
    _items.insert(targetIndex, item);
    _notify();
  }

  void moveItem(ConversionItem item, int delta) {
    final index = _items.indexOf(item);
    if (index < 0) return;
    final target = (index + delta).clamp(0, _items.length - 1);
    if (target == index) return;
    reorderItem(index, target > index ? target + 1 : target);
  }

  // ---------------------------------------------------------------------------
  // 保存
  // ---------------------------------------------------------------------------

  Future<String?> save({bool saveAs = false}) async {
    if (_items.isEmpty || _busy) return null;
    final item = _items.first;
    final converted = item.result;
    if (converted == null) return null;
    try {
      final path = await ConversionService.saveResult(
        bytes: converted.bytes,
        fileName: converted.suggestedFileName,
        sourcePath: item.path,
        saveAs: saveAs,
      );
      if (path == null) return null;
      item.savedPath = path;
      await _recordHistory([
        (
          sourceName: item.name,
          sourceFormat: item.format,
          targetFormat: item.target ?? _target ?? FileFormat.txt,
          outputPath: path,
          outputBytes: converted.bytes.length,
          sourcePath: item.path,
        ),
      ]);
      _notify();
      return path;
    } catch (error) {
      _error = _messageOf(error);
      _notify();
      return null;
    }
  }

  Future<String?> saveAll({bool saveAs = false}) async {
    if (_busy) return null;
    final done = _items
        .where((item) =>
            item.status == ConversionStatus.done && item.result != null)
        .toList();
    if (done.isEmpty) return null;
    try {
      final saved = await ConversionService.saveBatch(
        [
          for (final item in done)
            (
              fileName: item.result!.suggestedFileName,
              bytes: item.result!.bytes,
              sourcePath: item.path,
            ),
        ],
        saveAs: saveAs,
      );
      if (saved == null) return null;
      _savedFolder = saved.folder;
      final records = <({
        String sourceName,
        FileFormat sourceFormat,
        FileFormat targetFormat,
        String outputPath,
        int outputBytes,
        String? sourcePath,
      })>[];
      for (var index = 0; index < done.length; index++) {
        final item = done[index];
        item.savedPath = saved.paths[index];
        records.add((
          sourceName: item.name,
          sourceFormat: item.format,
          targetFormat: item.target!,
          outputPath: item.savedPath!,
          outputBytes: item.result!.bytes.length,
          sourcePath: item.path,
        ));
      }
      await _recordHistory(records);
      _notify();
      return saved.folder;
    } catch (error) {
      _error = _messageOf(error);
      _notify();
      return null;
    }
  }

  Future<void> _recordHistory(
    List<({
      String sourceName,
      FileFormat sourceFormat,
      FileFormat targetFormat,
      String outputPath,
      int outputBytes,
      String? sourcePath,
    })> records,
  ) async {
    for (final record in records) {
      // 同一源文件 + 同一目标格式只保留最新一条。
      _history = _history
          .where(
            (entry) =>
                !(entry.sourceName == record.sourceName &&
                    entry.targetFormat == record.targetFormat),
          )
          .toList();
      _history.insert(
        0,
        HistoryEntry(
          sourceName: record.sourceName,
          sourceFormat: record.sourceFormat,
          targetFormat: record.targetFormat,
          outputPath: record.outputPath,
          outputBytes: record.outputBytes,
          createdAt: DateTime.now(),
          sourcePath: record.sourcePath,
        ),
      );
    }
    _history = _history.take(20).toList();
    await HistoryStore.save(_history);
  }

  /// 用同一源文件和目标格式再转一次。
  Future<void> reconvert(HistoryEntry entry) async {
    if (_busy) return;
    final sourcePath = entry.sourcePath;
    if (sourcePath == null || sourcePath.isEmpty) {
      _error = '这条记录没有保存源文件路径，无法再转一次。请重新选择文件。';
      _notify();
      return;
    }
    if (!File(sourcePath).existsSync()) {
      _error = '源文件已移动或删除：$sourcePath';
      _notify();
      return;
    }
    try {
      final picked = await ConversionService.loadPath(sourcePath);
      _items
        ..clear()
        ..add(_itemFromPicked(picked));
      _error = null;
      _savedFolder = null;
      _target = null;
      _ensureTarget();
      if (targetsFor(picked.format).contains(entry.targetFormat)) {
        chooseTarget(entry.targetFormat);
        await convert();
      } else {
        _notice = '该源文件不再支持转换为 ${entry.targetFormat.label}，请重新选择目标格式。';
        _notify();
      }
    } catch (error) {
      _error = _messageOf(error);
      _notify();
    }
  }

  // ---------------------------------------------------------------------------
  // ZIP 解压
  // ---------------------------------------------------------------------------

  /// 把当前选中的 ZIP 解压到文件夹；返回目标文件夹。
  Future<String?> extractZip() async {
    if (_busy || _items.isEmpty) return null;
    final item = _items.first;
    if (item.format != FileFormat.zip) return null;
    try {
      final String folder;
      if (ConversionService.isDesktop) {
        final picked = await ConversionService.pickFolder(title: '选择解压目标文件夹');
        if (picked == null) return null;
        folder = picked;
      } else {
        folder = await ConversionService.documentsFolderPath();
      }
      final entries = ZipTools.extract(item.bytes);
      if (entries.isEmpty) {
        _error = '压缩包里没有可解压的文件。';
        _notify();
        return null;
      }
      var count = 0;
      for (final entry in entries) {
        final path = p.joinAll([folder, ...entry.name.split('/')]);
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(entry.bytes, flush: true);
        count++;
      }
      _notice = '已解压 $count 个文件到：$folder';
      _notify();
      return folder;
    } on FormatException catch (error) {
      _error = error.message;
      _notify();
      return null;
    } catch (error) {
      _error = '解压失败：$error';
      _notify();
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 监控文件夹
  // ---------------------------------------------------------------------------

  Future<void> pickWatchFolder() async {
    if (!ConversionService.isDesktop) return;
    final folder = await ConversionService.pickFolder(title: '选择要监控的文件夹');
    if (folder == null) return;
    _watchFolder = folder;
    if (_watching) {
      _startWatch();
    }
    _notify();
  }

  void toggleWatch() {
    if (!ConversionService.isDesktop) return;
    if (_watchFolder == null) {
      pickWatchFolder();
      return;
    }
    if (_watching) {
      _stopWatch();
    } else {
      _startWatch();
    }
    _notify();
  }

  void _startWatch() {
    final folder = _watchFolder;
    if (folder == null) return;
    try {
      _watchService.start(folder, _handleWatchedFile);
      _watching = true;
    } catch (error) {
      _watching = false;
      _error = '无法监控该文件夹：$error';
    }
  }

  void _stopWatch() {
    _watchService.stop();
    _watching = false;
  }

  Future<void> _handleWatchedFile(String path) async {
    if (!_watching || _watchInFlight.contains(path) || _watchGenerated.contains(path)) {
      return;
    }
    final name = p.basename(path);
    final format = FileFormat.fromExtension(name);
    if (format == null || format == FileFormat.zip) return;
    final target = _target;
    final List<FileFormat> targets = targetsFor(format);
    final FileFormat effective;
    if (target != null && targets.contains(target)) {
      effective = target;
    } else if (targets.isNotEmpty) {
      effective = targets.first;
    } else {
      return;
    }
    _watchInFlight.add(path);
    try {
      final picked = await ConversionService.loadPath(path);
      final result = await ConversionService.convert(
        file: picked,
        target: effective,
        pdfPageSize: _pdfPageSize,
        imageQuality: _imageQuality,
        imageMaxDimension: _imageMaxDimension,
        imageGrayscale: _imageGrayscale,
        imageCrop: _imageCrop,
      );
      final savedPath = await ConversionService.saveResult(
        bytes: result.bytes,
        fileName: result.suggestedFileName,
        sourcePath: path,
      );
      if (savedPath != null) {
        _watchGenerated.add(savedPath);
        await _recordHistory([
          (
            sourceName: picked.name,
            sourceFormat: picked.format,
            targetFormat: effective,
            outputPath: savedPath,
            outputBytes: result.bytes.length,
            sourcePath: path,
          ),
        ]);
        _notice = '监控文件夹已自动转换：$name → ${effective.label}';
        _notify();
      }
    } catch (error) {
      _notice = '监控文件夹处理「$name」失败：${_messageOf(error)}';
      _notify();
    } finally {
      _watchInFlight.remove(path);
    }
  }

  // ---------------------------------------------------------------------------

  Future<void> share(Rect origin) async {
    final path = _items.isEmpty ? null : _items.first.savedPath;
    if (path == null) return;
    try {
      await ConversionService.shareFile(path, origin: origin);
    } catch (error) {
      _error = _messageOf(error);
      _notify();
    }
  }

  Future<void> reveal() async {
    final path = _items.isEmpty ? null : _items.first.savedPath;
    if (path == null) return;
    await ConversionService.revealInFolder(path);
  }

  Future<void> openItem(ConversionItem item) async {
    final path = item.savedPath;
    if (path == null) return;
    await ConversionService.openFile(path);
  }

  Future<void> openHistory(HistoryEntry entry) async {
    await ConversionService.openFile(entry.outputPath);
  }

  Future<void> openHistoryWithOther(HistoryEntry entry) async {
    await ConversionService.openWithOtherApp(entry.outputPath);
  }

  Future<void> removeHistory(HistoryEntry entry) async {
    _history = _history.where((e) => e.outputPath != entry.outputPath).toList();
    await HistoryStore.save(_history);
    _notify();
  }

  void removeItem(ConversionItem item) {
    if (_busy) return;
    _items.remove(item);
    if (_items.isEmpty) {
      _target = null;
    } else {
      _ensureTarget();
    }
    _notify();
  }

  void reset() {
    if (_busy) return;
    _items.clear();
    _target = null;
    _error = null;
    _notice = null;
    _savedFolder = null;
    _notify();
  }

  void clearError() {
    _error = null;
    _notify();
  }

  void clearNotice() {
    _notice = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopWatch();
    for (final job in _jobs.values.toList()) {
      job.cancel();
    }
    _jobs.clear();
    super.dispose();
  }

  String _messageOf(Object error) {
    if (error is ConversionException) return error.message;
    if (error is ConversionCancelled) return '转换已取消。';
    if (error is PdfToolException) return error.message;
    return '$error';
  }
}

import 'dart:ui';

import 'package:converter_core/converter_core.dart';
import 'package:flutter/foundation.dart';

import '../services/conversion_service.dart';
import '../services/history_store.dart';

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
  ConversionJob? _currentJob;
  String? _error;
  String? _notice;
  String? _savedFolder;
  PdfPageSize _pdfPageSize = PdfPageSize.a4;
  int _imageQuality = 88;
  int _imageMaxDimension = 0;
  List<HistoryEntry> _history = [];
  String _statusText = '';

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
  List<HistoryEntry> get history => List.unmodifiable(_history);
  String get statusText => _statusText;
  bool get hasResult => _items.any((item) => item.result != null);
  int get completedCount =>
      _items.where((item) => item.status == ConversionStatus.done).length;

  /// 队列中所有文件都支持的目标格式；没有交集时退回第一个文件的目标。
  List<FileFormat> get availableTargets {
    if (_items.isEmpty) return const [];
    var targets = _items.first.format.supportedTargets.toList();
    if (_items.length > 1) {
      for (final item in _items.skip(1)) {
        targets = targets
            .where((format) => item.format.canConvertTo(format))
            .toList();
      }
      if (targets.isEmpty) {
        targets = _items.first.format.supportedTargets.toList();
      }
    }
    return targets;
  }

  Future<void> loadHistory() async {
    _history = await HistoryStore.load();
    notifyListeners();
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
      notifyListeners();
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
      notifyListeners();
    } catch (error) {
      _error = _messageOf(error);
      notifyListeners();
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
      notifyListeners();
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
    notifyListeners();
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
      item.target =
          _target != null && item.format.canConvertTo(_target!) ? _target : null;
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
    notifyListeners();
  }

  void setPdfPageSize(PdfPageSize size) {
    _pdfPageSize = size;
    notifyListeners();
  }

  void setImageQuality(int value) {
    _imageQuality = value.clamp(1, 100);
    notifyListeners();
  }

  void setImageMaxDimension(int value) {
    _imageMaxDimension = value;
    notifyListeners();
  }

  Future<void> convert() async {
    if (_items.isEmpty || _target == null || _busy) return;
    final runnable =
        _items.where((item) => item.target != null).toList(growable: false);
    if (runnable.isEmpty) {
      _error = '所选目标格式不适用于当前文件。';
      notifyListeners();
      return;
    }

    _busy = true;
    _cancelRequested = false;
    _error = null;
    _savedFolder = null;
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
    notifyListeners();

    for (var index = 0; index < runnable.length; index++) {
      if (_cancelRequested) break;
      final item = runnable[index];
      item.status = ConversionStatus.converting;
      item.stage = '准备中…';
      _statusText = runnable.length > 1
          ? '正在转换 ${index + 1}/${runnable.length}：${item.name}'
          : '正在本地转换…';
      notifyListeners();

      try {
        final job = await ConversionService.startConvert(
          file: item.toPickedFile(),
          target: item.target!,
          pdfPageSize: _pdfPageSize,
          imageQuality: _imageQuality,
          imageMaxDimension: _imageMaxDimension,
          onProgress: (stage, fraction) {
            item.stage = stage;
            item.progress = fraction;
            notifyListeners();
          },
        );
        _currentJob = job;
        final converted = await job.done;
        item.result = converted;
        item.progress = 1;
        item.status = ConversionStatus.done;
      } on ConversionCancelled {
        item.status = ConversionStatus.canceled;
        item.stage = '已取消';
        break;
      } catch (error) {
        item.status = ConversionStatus.failed;
        item.error = _messageOf(error);
        item.stage = '';
      } finally {
        _currentJob = null;
      }
      notifyListeners();
    }

    if (_cancelRequested) {
      for (final item in _items) {
        if (item.status == ConversionStatus.pending) {
          item.status = ConversionStatus.canceled;
          item.stage = '已取消';
        }
      }
    }

    _busy = false;
    _cancelRequested = false;
    _statusText = '';
    notifyListeners();
  }

  /// 取消当前及后续未开始的转换。
  void cancel() {
    if (!_busy) return;
    _cancelRequested = true;
    _currentJob?.cancel();
    _statusText = '正在取消…';
    notifyListeners();
  }

  double get overallProgress {
    if (_items.isEmpty) return 0;
    return _items
            .map((item) =>
                item.status == ConversionStatus.done ? 1.0 : item.progress)
            .reduce((a, b) => a + b) /
        _items.length;
  }

  Future<String?> save() async {
    if (_items.isEmpty || _busy) return null;
    final item = _items.first;
    final converted = item.result;
    if (converted == null) return null;
    try {
      final path = await ConversionService.saveResult(
        bytes: converted.bytes,
        fileName: converted.suggestedFileName,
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
        ),
      ]);
      notifyListeners();
      return path;
    } catch (error) {
      _error = _messageOf(error);
      notifyListeners();
      return null;
    }
  }

  Future<String?> saveAll() async {
    if (_busy) return null;
    final done = _items
        .where((item) =>
            item.status == ConversionStatus.done && item.result != null)
        .toList();
    if (done.isEmpty) return null;
    try {
      final saved = await ConversionService.saveBatch([
        for (final item in done)
          (
            fileName: item.result!.suggestedFileName,
            bytes: item.result!.bytes,
          ),
      ]);
      if (saved == null) return null;
      _savedFolder = saved.folder;
      final records = <({
        String sourceName,
        FileFormat sourceFormat,
        FileFormat targetFormat,
        String outputPath,
        int outputBytes,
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
        ));
      }
      await _recordHistory(records);
      notifyListeners();
      return saved.folder;
    } catch (error) {
      _error = _messageOf(error);
      notifyListeners();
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
        ),
      );
    }
    _history = _history.take(20).toList();
    await HistoryStore.save(_history);
  }

  Future<void> share(Rect origin) async {
    final path = _items.isEmpty ? null : _items.first.savedPath;
    if (path == null) return;
    try {
      await ConversionService.shareFile(path, origin: origin);
    } catch (error) {
      _error = _messageOf(error);
      notifyListeners();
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

  Future<void> removeHistory(HistoryEntry entry) async {
    _history = _history.where((e) => e.outputPath != entry.outputPath).toList();
    await HistoryStore.save(_history);
    notifyListeners();
  }

  void removeItem(ConversionItem item) {
    if (_busy) return;
    _items.remove(item);
    if (_items.isEmpty) {
      _target = null;
    } else {
      _ensureTarget();
    }
    notifyListeners();
  }

  void reset() {
    if (_busy) return;
    _items.clear();
    _target = null;
    _error = null;
    _notice = null;
    _savedFolder = null;
    notifyListeners();
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void clearNotice() {
    _notice = null;
    notifyListeners();
  }

  String _messageOf(Object error) {
    if (error is ConversionException) return error.message;
    if (error is ConversionCancelled) return '转换已取消。';
    return '$error';
  }
}

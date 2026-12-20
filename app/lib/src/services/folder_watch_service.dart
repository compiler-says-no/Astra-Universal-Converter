import 'dart:async';
import 'dart:io';

/// 监控文件夹：文件写入并稳定后回调，纯 Dart 实现（仅桌面端使用）。
class FolderWatchService {
  StreamSubscription<FileSystemEvent>? _subscription;
  final Map<String, Timer> _timers = {};
  bool _running = false;

  bool get isRunning => _running;

  void start(String folderPath, void Function(String path) onFile) {
    stop();
    final directory = Directory(folderPath);
    if (!directory.existsSync()) {
      throw const FileSystemException('监控的文件夹不存在');
    }
    _running = true;
    _subscription = directory
        .watch(
          events: FileSystemEvent.create |
              FileSystemEvent.modify |
              FileSystemEvent.move,
        )
        .listen((event) {
      final path = event is FileSystemMoveEvent
          ? (event.destination ?? '')
          : event.path;
      if (path.isEmpty) return;
      _timers.remove(path)?.cancel();
      _timers[path] = Timer(
        const Duration(milliseconds: 700),
        () => _checkStable(path, onFile),
      );
    });
  }

  Future<void> _checkStable(
    String path,
    void Function(String path) onFile,
  ) async {
    if (!_running) return;
    final name = path.split(Platform.pathSeparator).last;
    if (name.startsWith('.') || name.endsWith('.tmp') || name.endsWith('~')) {
      return;
    }
    final file = File(path);
    try {
      if (!await file.exists()) return;
      final size1 = await file.length();
      if (size1 <= 0) return;
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (!_running || !await file.exists()) return;
      final size2 = await file.length();
      if (size1 == size2 && size2 > 0) {
        onFile(path);
      }
    } catch (_) {
      // 文件可能已被移走，忽略本次事件。
    }
  }

  void stop() {
    _running = false;
    _subscription?.cancel();
    _subscription = null;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }
}

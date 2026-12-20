import 'dart:convert';
import 'dart:io';

import 'package:converter_core/converter_core.dart';
import 'package:path_provider/path_provider.dart';

class HistoryEntry {
  HistoryEntry({
    required this.sourceName,
    required this.sourceFormat,
    required this.targetFormat,
    required this.outputPath,
    required this.outputBytes,
    required this.createdAt,
    this.sourcePath,
  });

  final String sourceName;
  final FileFormat sourceFormat;
  final FileFormat targetFormat;
  final String outputPath;
  final int outputBytes;
  final DateTime createdAt;

  /// 源文件路径，用于“再转一次”；旧记录或移动端临时文件可能为空。
  final String? sourcePath;

  Map<String, dynamic> toJson() => {
        'sourceName': sourceName,
        'sourceFormat': sourceFormat.extension,
        'targetFormat': targetFormat.extension,
        'outputPath': outputPath,
        'outputBytes': outputBytes,
        'createdAt': createdAt.toIso8601String(),
        'sourcePath': sourcePath,
      };

  static HistoryEntry? fromJson(Map<String, dynamic> json) {
    final source = FileFormat.fromExtension(json['sourceFormat'] as String? ?? '');
    final target = FileFormat.fromExtension(json['targetFormat'] as String? ?? '');
    final path = json['outputPath'] as String?;
    final created = DateTime.tryParse(json['createdAt'] as String? ?? '');
    if (source == null || target == null || path == null || created == null) {
      return null;
    }
    return HistoryEntry(
      sourceName: json['sourceName'] as String? ?? '未知文件',
      sourceFormat: source,
      targetFormat: target,
      outputPath: path,
      outputBytes: (json['outputBytes'] as num?)?.toInt() ?? 0,
      createdAt: created,
      sourcePath: json['sourcePath'] as String?,
    );
  }
}

/// 最近转换记录仅保存在本机应用数据目录，不上传。
class HistoryStore {
  static const _maxEntries = 20;

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    final folder = Directory('${dir.path}/UniversalConverter');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    return File('${folder.path}/history.json');
  }

  static Future<List<HistoryEntry>> load() async {
    try {
      final file = await _file();
      if (!file.existsSync()) return [];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return [];
      return raw
          .whereType<Map<String, dynamic>>()
          .map(HistoryEntry.fromJson)
          .whereType<HistoryEntry>()
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<HistoryEntry> entries) async {
    try {
      final file = await _file();
      final trimmed = entries.take(_maxEntries).toList();
      await file.writeAsString(
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 历史记录失败不影响转换。
    }
  }
}

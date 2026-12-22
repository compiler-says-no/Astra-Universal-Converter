import 'dart:typed_data';

import 'package:archive/archive.dart';

/// ZIP 打包/解压工具。
///
/// 解压时做路径清洗，拒绝 `..` 越界与绝对路径；单条目与总解压大小设有上限，
/// 避免压缩炸弹拖垮内存。
class ZipTools {
  static const int maxEntryBytes = 200 * 1024 * 1024;
  static const int maxTotalBytes = 400 * 1024 * 1024;

  /// 把单个文件打包为 ZIP。
  static Uint8List packSingle(String fileName, Uint8List bytes) {
    final archive = Archive();
    archive.addFile(ArchiveFile.bytes(_safeName(fileName), bytes));
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// 把多个文件打包为一个 ZIP。
  static Uint8List pack(List<({String name, Uint8List bytes})> files) {
    final archive = Archive();
    final used = <String>{};
    for (final file in files) {
      var name = _safeName(file.name);
      if (!used.add(name)) {
        var index = 1;
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        while (!used.add('$stem ($index)$ext')) {
          index++;
        }
        name = '$stem ($index)$ext';
      }
      archive.addFile(ArchiveFile.bytes(name, file.bytes));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// 列出 ZIP 内的文件条目（忽略目录条目）。
  static List<String> list(Uint8List bytes) {
    final archive = _decode(bytes);
    return [
      for (final file in archive.files)
        if (file.isFile) file.name,
    ];
  }

  /// 解压所有文件条目，返回安全文件名与字节。
  static List<({String name, Uint8List bytes})> extract(Uint8List bytes) {
    final archive = _decode(bytes);
    final result = <({String name, Uint8List bytes})>[];
    var total = 0;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final size = file.size;
      if (size > maxEntryBytes) {
        throw FormatException('压缩包内的「${file.name}」超过 200 MB 上限。');
      }
      total += size;
      if (total > maxTotalBytes) {
        throw const FormatException('压缩包解压后总大小超过 400 MB 上限。');
      }
      final data = file.content;
      result.add((name: _safeName(file.name), bytes: data));
    }
    return result;
  }

  static Archive _decode(Uint8List bytes) {
    // archive 的 ZipDecoder 对任意垃圾字节很宽松（返回空归档），
    // 这里先校验 ZIP 本地文件头 / 中央目录 / 空归档签名，再交给解码器。
    final isZip = bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        ((bytes[2] == 0x03 && bytes[3] == 0x04) ||
            (bytes[2] == 0x05 && bytes[3] == 0x06) ||
            (bytes[2] == 0x07 && bytes[3] == 0x08));
    if (!isZip) {
      throw const FormatException('无法解压：文件不是有效的 ZIP，或已损坏/加密。');
    }
    try {
      return ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('无法解压：文件不是有效的 ZIP，或已损坏/加密。');
    }
  }

  /// 清洗压缩包内路径：去掉盘符、绝对路径与 `..`，保留目录层级。
  static String _safeName(String name) {
    var value = name.replaceAll('\\', '/').trim();
    value = value.replaceAll(RegExp(r'^[A-Za-z]:'), '');
    value = value.replaceAll(RegExp(r'^/+'), '');
    final parts = <String>[];
    for (final part in value.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(part.replaceAll(RegExp(r'[\x00-\x1F<>:"|?*]'), '_'));
    }
    final cleaned = parts.join('/');
    return cleaned.isEmpty ? '未命名文件' : cleaned;
  }
}

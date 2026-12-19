import 'dart:convert';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

class DecodedText {
  const DecodedText(this.text, this.encoding);

  final String text;
  final String encoding;
}

/// 解码用户文件：优先 BOM，其次严格 UTF-8，最后回退 GB18030（兼容 GBK）。
/// 不依赖任何系统编码库。
DecodedText decodeTextBytes(Uint8List bytes, {bool allowGbk = true}) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return DecodedText(utf8.decode(bytes.sublist(3), allowMalformed: true), 'UTF-8');
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return DecodedText(_decodeUtf16(bytes.sublist(2), littleEndian: true), 'UTF-16LE');
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return DecodedText(_decodeUtf16(bytes.sublist(2), littleEndian: false), 'UTF-16BE');
  }

  try {
    return DecodedText(utf8.decode(bytes), 'UTF-8');
  } on FormatException {
    if (allowGbk) {
      try {
        return DecodedText(gbk_bytes.decode(bytes), 'GBK');
      } catch (_) {
        // 继续走容错 UTF-8。
      }
    }
    return DecodedText(utf8.decode(bytes, allowMalformed: true), 'UTF-8(容错)');
  }
}

String _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
  final codeUnits = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    final unit = littleEndian
        ? bytes[i] | (bytes[i + 1] << 8)
        : (bytes[i] << 8) | bytes[i + 1];
    codeUnits.add(unit);
  }
  return String.fromCharCodes(codeUnits);
}

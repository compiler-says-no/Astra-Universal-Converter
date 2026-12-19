import 'dart:convert';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

import '../internal/text_codec.dart';

/// 文本编码转换：UTF-8 / UTF-8 BOM / UTF-16 LE / UTF-16 BE / GBK。
///
/// 全部为纯 Dart 实现；GBK 不支持的字符会给出明确错误，而不是静默替换。
class TextEncodingConverter {
  static const List<String> encodings = [
    'UTF-8',
    'UTF-8 BOM',
    'UTF-16 LE',
    'UTF-16 BE',
    'GBK',
  ];

  /// 识别传入字节的编码；识别不出时返回「UTF-8」。
  static String detect(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return 'UTF-8 BOM';
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return 'UTF-16 LE';
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return 'UTF-16 BE';
    }
    try {
      utf8.decode(bytes);
      return 'UTF-8';
    } on FormatException {
      return 'GBK';
    }
  }

  /// 按指定编码解码；[encoding] 为空时自动识别。
  static String decode(Uint8List bytes, {String? encoding}) {
    final target = encoding ?? detect(bytes);
    switch (target) {
      case 'UTF-8':
        return _decodeUtf8(_stripUtf8Bom(bytes));
      case 'UTF-8 BOM':
        return _decodeUtf8(_stripUtf8Bom(bytes));
      case 'UTF-16 LE':
        final data = _hasBom(bytes, 0xFF, 0xFE) ? bytes.sublist(2) : bytes;
        return _decodeUtf16(data, littleEndian: true);
      case 'UTF-16 BE':
        final data = _hasBom(bytes, 0xFE, 0xFF) ? bytes.sublist(2) : bytes;
        return _decodeUtf16(data, littleEndian: false);
      case 'GBK':
        try {
          return gbk_bytes.decode(bytes);
        } catch (_) {
          throw const FormatException('文件不是有效的 GBK 编码。');
        }
      default:
        throw FormatException('不支持的编码：$target');
    }
  }

  static Uint8List encode(String text, String encoding) {
    switch (encoding) {
      case 'UTF-8':
        return Uint8List.fromList(utf8.encode(text));
      case 'UTF-8 BOM':
        return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]);
      case 'UTF-16 LE':
        return Uint8List.fromList([0xFF, 0xFE, ..._encodeUtf16(text, littleEndian: true)]);
      case 'UTF-16 BE':
        return Uint8List.fromList([0xFE, 0xFF, ..._encodeUtf16(text, littleEndian: false)]);
      case 'GBK':
        try {
          final bytes = gbk_bytes.encode(text);
          // gbk_codec 对未收录字符会直接写入 Unicode 码点，必须拦截，
          // 否则转成 Uint8List 时会被截断成错误字节且不报错。
          if (bytes.any((byte) => byte < 0 || byte > 0xFF)) {
            throw const FormatException('文本包含 GBK 无法表示的字符，请改用 UTF-8。');
          }
          final encoded = Uint8List.fromList(bytes);
          if (gbk_bytes.decode(encoded) != text) {
            throw const FormatException('文本包含 GBK 无法表示的字符，请改用 UTF-8。');
          }
          return encoded;
        } on FormatException {
          rethrow;
        } catch (_) {
          throw const FormatException('文本包含 GBK 无法表示的字符，请改用 UTF-8。');
        }
      default:
        throw FormatException('不支持的编码：$encoding');
    }
  }

  /// 读取文件并转成目标编码；[source] 为空时自动识别。
  static Uint8List convert(
    Uint8List bytes, {
    required String target,
    String? source,
  }) {
    final text = decode(bytes, encoding: source);
    return encode(text, target);
  }

  /// 与 [decodeTextBytes] 一致，供需要自动识别并展示编码的场景使用。
  static DecodedText decodeAuto(Uint8List bytes) => decodeTextBytes(bytes);

  static bool _hasBom(Uint8List bytes, int first, int second) =>
      bytes.length >= 2 && bytes[0] == first && bytes[1] == second;

  static Uint8List _stripUtf8Bom(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return bytes.sublist(3);
    }
    return bytes;
  }

  static String _decodeUtf8(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('文件不是有效的 UTF-8 编码。');
    }
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final codeUnits = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      codeUnits.add(
        littleEndian ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1],
      );
    }
    return String.fromCharCodes(codeUnits);
  }

  static List<int> _encodeUtf16(String text, {required bool littleEndian}) {
    final result = <int>[];
    for (final unit in text.codeUnits) {
      if (littleEndian) {
        result.add(unit & 0xFF);
        result.add((unit >> 8) & 0xFF);
      } else {
        result.add((unit >> 8) & 0xFF);
        result.add(unit & 0xFF);
      }
    }
    return result;
  }
}

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';
import 'package:html/parser.dart' as html_parser;

import 'encoding_converter.dart';

/// 乱码修复结果。
class MojibakeResult {
  const MojibakeResult({
    required this.text,
    required this.changed,
    required this.note,
  });

  final String text;
  final bool changed;
  final String note;
}

/// 文本编码 / 转码小工具（纯 Dart、离线）。
class TextCodecs {
  TextCodecs._();

  // ---------------------------------------------------------------------------
  // Base64
  // ---------------------------------------------------------------------------

  static String base64EncodeText(
    String text, {
    bool urlSafe = false,
    bool padding = true,
    bool wrap = false,
  }) {
    var out = base64Encode(utf8.encode(text));
    if (urlSafe) {
      out = out.replaceAll('+', '-').replaceAll('/', '_');
    }
    if (!padding) out = out.replaceAll('=', '');
    if (wrap) {
      final buffer = StringBuffer();
      for (var i = 0; i < out.length; i += 76) {
        if (i > 0) buffer.write('\n');
        buffer.write(out.substring(i, min(i + 76, out.length)));
      }
      return buffer.toString();
    }
    return out;
  }

  static String base64DecodeText(String input) =>
      _decodeUtf8Strict(base64DecodeBytes(input));

  /// 解码 Base64 为原始字节（支持 URL-safe、缺少填充与 data URI）。
  static Uint8List base64DecodeBytes(String input) {
    var text = input.trim();
    if (text.isEmpty) {
      throw const FormatException('请先输入要解码的 Base64 内容。');
    }
    // 兼容 data URI：data:image/png;base64,xxxx
    final comma = text.indexOf(',');
    if (text.startsWith('data:') && comma > 0 && text.substring(0, comma).contains(';base64')) {
      text = text.substring(comma + 1);
    }
    text = text.replaceAll(RegExp(r'\s+'), '').replaceAll('-', '+').replaceAll('_', '/');
    final mod = text.length % 4;
    if (mod == 1) {
      throw const FormatException('Base64 内容长度不正确，无法解码。');
    }
    if (mod > 0) text = text.padRight(text.length + (4 - mod), '=');
    try {
      return base64Decode(text);
    } catch (_) {
      throw const FormatException('输入不是有效的 Base64 内容。');
    }
  }

  // ---------------------------------------------------------------------------
  // Base32（RFC 4648）
  // ---------------------------------------------------------------------------

  static const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static String base32EncodeText(String text, {bool padding = true}) {
    final bytes = utf8.encode(text);
    final buffer = StringBuffer();
    var bufferBits = 0;
    var bits = 0;
    for (final byte in bytes) {
      bufferBits = (bufferBits << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        buffer.write(_base32Alphabet[(bufferBits >> bits) & 0x1F]);
      }
    }
    if (bits > 0) {
      buffer.write(_base32Alphabet[(bufferBits << (5 - bits)) & 0x1F]);
    }
    var out = buffer.toString();
    if (padding) {
      while (out.length % 8 != 0) {
        out += '=';
      }
    }
    return out;
  }

  static String base32DecodeText(String input) {
    var text = input.toUpperCase().replaceAll(RegExp(r'\s+'), '');
    if (text.isEmpty) {
      throw const FormatException('请先输入要解码的 Base32 内容。');
    }
    text = text.replaceAll('=', '');
    final bytes = <int>[];
    var buffer = 0;
    var bits = 0;
    for (var i = 0; i < text.length; i++) {
      final value = _base32Alphabet.indexOf(text[i]);
      if (value < 0) {
        throw FormatException('Base32 含有非法字符：${text[i]}');
      }
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add((buffer >> bits) & 0xFF);
      }
    }
    return _decodeUtf8Strict(Uint8List.fromList(bytes));
  }

  // ---------------------------------------------------------------------------
  // Hex
  // ---------------------------------------------------------------------------

  static String hexEncodeText(String text, {bool upper = false}) {
    final hex = utf8.encode(text).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return upper ? hex.toUpperCase() : hex;
  }

  static String hexDecodeText(String input) =>
      _decodeUtf8Strict(hexDecodeBytes(input));

  /// 解码十六进制为原始字节（忽略空格、冒号、逗号、横线与 0x 前缀）。
  static Uint8List hexDecodeBytes(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'0x', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\s:,-]+'), '');
    if (cleaned.isEmpty) {
      throw const FormatException('请先输入要解码的十六进制内容。');
    }
    if (cleaned.length.isOdd) {
      throw const FormatException('十六进制内容长度必须为偶数。');
    }
    if (!RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned)) {
      throw const FormatException('十六进制内容包含非 0-9 / A-F 的字符。');
    }
    final bytes = <int>[];
    for (var i = 0; i < cleaned.length; i += 2) {
      bytes.add(int.parse(cleaned.substring(i, i + 2), radix: 16));
    }
    return Uint8List.fromList(bytes);
  }

  // ---------------------------------------------------------------------------
  // URL 百分号编码
  // ---------------------------------------------------------------------------

  static String urlEncodeText(String text, {bool componentOnly = true}) {
    return componentOnly ? Uri.encodeComponent(text) : Uri.encodeFull(text);
  }

  static String urlDecodeText(String text, {bool componentOnly = true}) {
    try {
      return componentOnly ? Uri.decodeComponent(text) : Uri.decodeFull(text);
    } catch (_) {
      throw const FormatException('URL 编码内容不合法（存在不完整的 %xx 序列）。');
    }
  }

  // ---------------------------------------------------------------------------
  // HTML 实体
  // ---------------------------------------------------------------------------

  static String htmlEncodeText(String text, {bool encodeNonAscii = false}) {
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      switch (rune) {
        case 0x26:
          buffer.write('&amp;');
        case 0x3C:
          buffer.write('&lt;');
        case 0x3E:
          buffer.write('&gt;');
        case 0x22:
          buffer.write('&quot;');
        case 0x27:
          buffer.write('&#39;');
        default:
          if (encodeNonAscii && rune > 0x7E) {
            buffer.write('&#x${rune.toRadixString(16).toUpperCase()};');
          } else {
            buffer.writeCharCode(rune);
          }
      }
    }
    return buffer.toString();
  }

  static String htmlDecodeText(String text) => html_parser.parseFragment(text).text ?? '';

  // ---------------------------------------------------------------------------
  // Unicode 转义
  // ---------------------------------------------------------------------------

  static String unicodeEscape(String text, {bool asciiOnly = true}) {
    final buffer = StringBuffer();
    for (final unit in text.codeUnits) {
      if (unit == 0x0A || unit == 0x0D || unit == 0x09) {
        buffer.writeCharCode(unit);
        continue;
      }
      if (asciiOnly && unit >= 0x20 && unit <= 0x7E) {
        buffer.writeCharCode(unit);
      } else {
        buffer.write('\\u${unit.toRadixString(16).padLeft(4, '0').toUpperCase()}');
      }
    }
    return buffer.toString();
  }

  static String unicodeUnescape(String text) {
    final pattern = RegExp(r'\\u\{([0-9a-fA-F]{1,6})\}|\\u([0-9a-fA-F]{4})|\\U([0-9a-fA-F]{8})');
    return text.replaceAllMapped(pattern, (match) {
      final braced = match.group(1);
      final four = match.group(2);
      final eight = match.group(3);
      final hex = braced ?? four ?? eight ?? '0';
      final value = int.parse(hex, radix: 16);
      if (value > 0x10FFFF) return match.group(0)!;
      return String.fromCharCode(value);
    });
  }

  // ---------------------------------------------------------------------------
  // Quoted-printable
  // ---------------------------------------------------------------------------

  static String quotedPrintableEncode(String text) {
    final bytes = utf8.encode(text);
    final out = StringBuffer();
    var lineLength = 0;

    void writeToken(String token) {
      if (lineLength + token.length > 75) {
        out.write('=\r\n');
        lineLength = 0;
      }
      out.write(token);
      lineLength += token.length;
    }

    for (var i = 0; i < bytes.length; i++) {
      final b = bytes[i];
      if (b == 0x0D && i + 1 < bytes.length && bytes[i + 1] == 0x0A) {
        out.write('\r\n');
        lineLength = 0;
        i++;
        continue;
      }
      if (b == 0x0A) {
        out.write('\r\n');
        lineLength = 0;
        continue;
      }
      if (b == 0x20 || b == 0x09) {
        final next = i + 1 < bytes.length ? bytes[i + 1] : null;
        final atLineEnd = next == null ||
            next == 0x0A ||
            next == 0x0D ||
            lineLength + 1 > 75;
        final token = atLineEnd
            ? '=${b.toRadixString(16).padLeft(2, '0').toUpperCase()}'
            : String.fromCharCode(b);
        writeToken(token);
        continue;
      }
      if (b >= 33 && b <= 126 && b != 0x3D) {
        writeToken(String.fromCharCode(b));
      } else {
        writeToken('=${b.toRadixString(16).padLeft(2, '0').toUpperCase()}');
      }
    }
    return out.toString();
  }

  static String quotedPrintableDecode(String input) {
    final bytes = <int>[];
    var i = 0;
    while (i < input.length) {
      final char = input[i];
      if (char == '=') {
        if (i + 1 < input.length && input[i + 1] == '\r' && i + 2 < input.length && input[i + 2] == '\n') {
          i += 3;
          continue;
        }
        if (i + 1 < input.length && input[i + 1] == '\n') {
          i += 2;
          continue;
        }
        if (i + 2 < input.length) {
          final hex = input.substring(i + 1, i + 3);
          final value = int.tryParse(hex, radix: 16);
          if (value != null && RegExp(r'^[0-9a-fA-F]{2}$').hasMatch(hex)) {
            bytes.add(value);
            i += 3;
            continue;
          }
        }
        bytes.add(0x3D);
        i++;
        continue;
      }
      final unit = input.codeUnitAt(i);
      if (unit < 0x80) {
        bytes.add(unit);
      } else {
        bytes.addAll(utf8.encode(char));
      }
      i++;
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  // ---------------------------------------------------------------------------
  // 凯撒移位 / ROT13
  // ---------------------------------------------------------------------------

  static String caesar(String text, int shift, {bool decrypt = false}) {
    var offset = shift % 26;
    if (offset < 0) offset += 26;
    if (decrypt) offset = (26 - offset) % 26;
    if (offset == 0) return text;
    final buffer = StringBuffer();
    for (final unit in text.codeUnits) {
      if (unit >= 0x41 && unit <= 0x5A) {
        buffer.writeCharCode(0x41 + ((unit - 0x41 + offset) % 26));
      } else if (unit >= 0x61 && unit <= 0x7A) {
        buffer.writeCharCode(0x61 + ((unit - 0x61 + offset) % 26));
      } else {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString();
  }

  // ---------------------------------------------------------------------------
  // 全角 / 半角、大小写
  // ---------------------------------------------------------------------------

  static String toHalfwidth(String text) {
    final buffer = StringBuffer();
    for (final unit in text.codeUnits) {
      if (unit == 0x3000) {
        buffer.writeCharCode(0x20);
      } else if (unit >= 0xFF01 && unit <= 0xFF5E) {
        buffer.writeCharCode(unit - 0xFEE0);
      } else {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString();
  }

  static String toFullwidth(String text) {
    final buffer = StringBuffer();
    for (final unit in text.codeUnits) {
      if (unit == 0x20) {
        buffer.writeCharCode(0x3000);
      } else if (unit >= 0x21 && unit <= 0x7E) {
        buffer.writeCharCode(unit + 0xFEE0);
      } else {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString();
  }

  static String changeCase(String text, String mode) {
    switch (mode) {
      case 'upper':
        return text.toUpperCase();
      case 'lower':
        return text.toLowerCase();
      case 'title':
        return text.replaceAllMapped(
          RegExp(r'[A-Za-z]+'),
          (m) {
            final word = m.group(0)!;
            return word[0].toUpperCase() + word.substring(1).toLowerCase();
          },
        );
      default:
        throw FormatException('不支持的转换方式：$mode');
    }
  }

  // ---------------------------------------------------------------------------
  // 自动识别编码
  // ---------------------------------------------------------------------------

  /// 判断粘贴文本的编码特征（基于文本形态的启发式判断）。
  static String detectTextEncodingReport(String text) {
    final lines = <String>[];
    final hasNonAscii = text.codeUnits.any((u) => u > 0x7F);
    final hasReplacement = text.contains('\uFFFD');
    final hasBom = text.startsWith('\uFEFF');
    lines.add('字符数：${text.length}');
    lines.add('是否纯 ASCII：${hasNonAscii ? '否' : '是'}');
    if (!hasNonAscii) {
      lines.add('结论：纯 ASCII 文本，常见编码（UTF-8 / GBK / Latin-1）均兼容。');
      return lines.join('\n');
    }
    lines.add('是否包含替换字符 ：${hasReplacement ? '是（原文件解码时可能已丢失信息）' : '否'}');
    if (hasBom) {
      lines.add('开头包含 U+FEFF（BOM 字符），可能原文件带 BOM。');
    }
    var gbkOk = false;
    try {
      final bytes = _gbkEncode(text);
      gbkOk = gbk_bytes.decode(bytes) == text;
    } catch (_) {
      gbkOk = false;
    }
    lines.add('能否完整表示为 GBK：${gbkOk ? '是' : '否'}');
    final latinMojibake = _looksLikeLatinMojibake(text);
    if (latinMojibake) {
      lines.add('疑似乱码：文本里出现大量 Ã / Â / æ / å / ç / ï»¿ 等字符，像是 UTF-8 字节被按 Latin-1 / Windows-1252 读取。可用「乱码修复」。');
    }
    if (hasReplacement) {
      lines.add('建议：原文件可能不是 UTF-8，请回原文件用「文件编码转换」按 GBK / UTF-16 重新读取。');
    } else if (gbkOk && !latinMojibake) {
      lines.add('结论：可能是 UTF-8 或 GBK 文本；中文场景下建议优先保存为 UTF-8。');
    } else {
      lines.add('结论：最可能是 UTF-8 文本（含 GBK 无法表示的字符）。');
    }
    return lines.join('\n');
  }

  /// 判断原始字节的编码并给出说明。
  static String detectBytesReport(Uint8List bytes) {
    final lines = <String>[];
    lines.add('字节数：${bytes.length}');
    final head = bytes.take(16).map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ');
    lines.add('开头字节：$head${bytes.length > 16 ? ' …' : ''}');
    String? bom;
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      bom = 'UTF-8 BOM';
    } else if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      bom = 'UTF-16 LE BOM';
    } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      bom = 'UTF-16 BE BOM';
    }
    lines.add('BOM：${bom ?? '无'}');
    var utf8Ok = true;
    try {
      utf8.decode(bytes);
    } catch (_) {
      utf8Ok = false;
    }
    lines.add('合法 UTF-8：${utf8Ok ? '是' : '否'}');
    var gbkOk = true;
    try {
      gbk_bytes.decode(bytes);
    } catch (_) {
      gbkOk = false;
    }
    lines.add('可解码为 GBK：${gbkOk ? '是' : '否'}');
    final detected = TextEncodingConverter.detect(bytes);
    lines.add('推荐编码：$detected');
    try {
      final preview = TextEncodingConverter.decode(bytes, encoding: detected);
      final shown = preview.length > 300 ? '${preview.substring(0, 300)}…' : preview;
      lines.add('预览：\n$shown');
    } catch (error) {
      lines.add('预览失败：$error');
    }
    return lines.join('\n');
  }

  // ---------------------------------------------------------------------------
  // 乱码修复
  // ---------------------------------------------------------------------------

  /// 尝试常见的错码还原：UTF-8 被当 Latin-1/GBK 读、GBK 被当 Latin-1 读等。
  static MojibakeResult fixMojibake(String input) {
    if (input.isEmpty) {
      throw const FormatException('请先输入需要修复的乱码文本。');
    }
    final original = _mojibakeScore(input);
    final attempts = <(String, String Function())>[
      ('UTF-8 被按 Latin-1 读取', () => utf8.decode(_latin1Encode(input))),
      ('UTF-8 被按 Windows-1252 读取', () => utf8.decode(_cp1252Encode(input)!)),
      ('UTF-8 被按 GBK 读取', () => utf8.decode(_gbkEncode(input))),
      ('GBK 被按 Windows-1252 读取', () => gbk_bytes.decode(_cp1252Encode(input)!)),
      ('GBK 被按 Latin-1 读取', () => gbk_bytes.decode(_latin1Encode(input))),
    ];
    for (final attempt in attempts) {
      try {
        final candidate = attempt.$2();
        if (candidate == input) continue;
        if (candidate.contains('\uFFFD')) continue;
        if (candidate.codeUnits.any((u) => u < 0x20 && u != 0x0A && u != 0x0D && u != 0x09)) {
          continue;
        }
        final score = _mojibakeScore(candidate);
        final shorter = candidate.length <= input.length * 0.75 && _hasCjk(candidate);
        if (score > original || shorter) {
          return MojibakeResult(
            text: candidate,
            changed: true,
            note: '已按「${attempt.$1}」还原，请核对内容是否正确。',
          );
        }
      } catch (_) {
        // 当前假设不成立，尝试下一种。
      }
    }
    return MojibakeResult(
      text: input,
      changed: false,
      note: '没有匹配到常见错码模式，文本保持不变。如果仍显示异常，请用「文件编码转换」指定原始编码重新读取文件。',
    );
  }

  static bool _hasCjk(String text) =>
      text.runes.any((rune) => rune >= 0x4E00 && rune <= 0x9FFF);

  static double _mojibakeScore(String text) {
    var score = 0.0;
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF) {
        score += 3;
      } else if (rune >= 0x20 && rune <= 0x7E) {
        score += 1;
      } else if (rune >= 0x80 && rune <= 0xFF) {
        score -= 2; // Latin-1 高位字符在乱码中最常见
      } else if (rune >= 0x2000 && rune <= 0x20CF) {
        score -= 1.5; // 弯引号、破折号等来自 Windows-1252 解码
      } else if (rune >= 0xE000 && rune <= 0xF8FF) {
        score -= 4; // 私用区字符：GBK 误解 UTF-8 字节时常见
      } else if (rune == 0xFFFD) {
        score -= 5;
      } else {
        score += 0.2;
      }
    }
    // 同样的内容，字符数更少说明多字节被还原了。
    score -= text.length * 0.4;
    return score;
  }

  static bool _looksLikeLatinMojibake(String text) {
    if (text.contains('ï»¿')) return true;
    final pattern = RegExp(r'[ÃÂ][\u0080-\u00BF]|[æåçèé][\u0080-\u00BF]|â€');
    return pattern.hasMatch(text);
  }

  static Uint8List _latin1Encode(String text) {
    final bytes = <int>[];
    for (final unit in text.codeUnits) {
      if (unit > 0xFF) throw const FormatException('包含 Latin-1 之外的字符');
      bytes.add(unit);
    }
    return Uint8List.fromList(bytes);
  }

  static const Map<int, int> _cp1252Map = {
    0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85,
    0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A,
    0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92,
    0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97,
    0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C,
    0x017E: 0x9E, 0x0178: 0x9F,
  };

  static Uint8List? _cp1252Encode(String text) {
    final bytes = <int>[];
    for (final unit in text.codeUnits) {
      if (unit <= 0xFF) {
        bytes.add(unit);
      } else if (_cp1252Map.containsKey(unit)) {
        bytes.add(_cp1252Map[unit]!);
      } else {
        return null;
      }
    }
    return Uint8List.fromList(bytes);
  }

  static Map<int, int>? _gbkReverse;

  /// gbk_codec 编码器对少量字符（如部分 GBK 扩展区）会直接写出 Unicode 码点；
  /// 这里用解码表反推真实的 GBK 双字节，保证乱码还原能得到原始字节。
  static Uint8List _gbkEncode(String text) {
    try {
      final bytes = gbk_bytes.encode(text);
      if (!bytes.any((b) => b < 0 || b > 0xFF) &&
          gbk_bytes.decode(Uint8List.fromList(bytes)) == text) {
        return Uint8List.fromList(bytes);
      }
    } catch (_) {
      // 继续尝试查表编码。
    }
    var reverse = _gbkReverse;
    if (reverse == null) {
      reverse = <int, int>{};
      for (var lead = 0x81; lead <= 0xFE; lead++) {
        for (var trail = 0x40; trail <= 0xFE; trail++) {
          if (trail == 0x7F) continue;
          try {
            final decoded = gbk_bytes.decode([lead, trail]);
            if (decoded.length == 1) {
              reverse.putIfAbsent(decoded.codeUnitAt(0), () => (lead << 8) | trail);
            }
          } catch (_) {
            // 非法双字节跳过。
          }
        }
      }
      _gbkReverse = reverse;
    }
    final bytes = <int>[];
    for (final unit in text.codeUnits) {
      if (unit < 0x80) {
        bytes.add(unit);
      } else if (reverse.containsKey(unit)) {
        final code = reverse[unit]!;
        bytes.add((code >> 8) & 0xFF);
        bytes.add(code & 0xFF);
      } else {
        throw const FormatException('包含 GBK 之外的字符');
      }
    }
    return Uint8List.fromList(bytes);
  }

  static String _decodeUtf8Strict(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('解码结果不是有效的 UTF-8 文本，可能不是文本内容。');
    }
  }

  // ---------------------------------------------------------------------------
  // JWT
  // ---------------------------------------------------------------------------

  static String jwtDecode(String token) {
    final parts = token.trim().split('.');
    if (parts.length < 2 || parts.length > 3) {
      throw const FormatException('JWT 格式不正确：应为 header.payload.signature 三段。');
    }
    String decodeSegment(String segment) {
      var normalized = segment.replaceAll('-', '+').replaceAll('_', '/');
      final mod = normalized.length % 4;
      if (mod > 0) normalized = normalized.padRight(normalized.length + (4 - mod), '=');
      final bytes = base64Decode(normalized);
      return utf8.decode(bytes);
    }

    String pretty(String raw) {
      try {
        return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
      } catch (_) {
        return raw;
      }
    }

    final header = pretty(decodeSegment(parts[0]));
    final payload = pretty(decodeSegment(parts[1]));
    final signature = parts.length == 3 && parts[2].isNotEmpty ? parts[2] : '（无）';
    return 'Header:\n$header\n\nPayload:\n$payload\n\nSignature（仅展示，未校验）:\n$signature';
  }

  // ---------------------------------------------------------------------------
  // UUID / 随机密码
  // ---------------------------------------------------------------------------

  static List<String> generateUuids(int count) {
    final random = Random.secure();
    final result = <String>[];
    for (var n = 0; n < count; n++) {
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 0x0F) | 0x40;
      bytes[8] = (bytes[8] & 0x3F) | 0x80;
      final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      result.add(
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}',
      );
    }
    return result;
  }

  static String generatePassword(
    int length, {
    bool upper = true,
    bool lower = true,
    bool digits = true,
    bool symbols = true,
  }) {
    if (length < 4) {
      throw const FormatException('密码长度至少为 4 位。');
    }
    const upperChars = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
    const lowerChars = 'abcdefghijkmnopqrstuvwxyz';
    const digitChars = '23456789';
    const symbolChars = '!@#\$%^&*()-_=+[]{};:,.?';
    final pools = <String>[
      if (upper) upperChars,
      if (lower) lowerChars,
      if (digits) digitChars,
      if (symbols) symbolChars,
    ];
    if (pools.isEmpty) {
      throw const FormatException('至少需要选择一类字符。');
    }
    final all = pools.join();
    final random = Random.secure();
    final chars = <String>[
      for (final pool in pools) pool[random.nextInt(pool.length)],
    ];
    while (chars.length < length) {
      chars.add(all[random.nextInt(all.length)]);
    }
    for (var i = chars.length - 1; i > 0; i--) {
      final j = random.nextInt(i + 1);
      final tmp = chars[i];
      chars[i] = chars[j];
      chars[j] = tmp;
    }
    return chars.join();
  }

  static String generateCredentials({int passwordLength = 20}) {
    final uuids = generateUuids(3);
    final passwords = [
      for (var i = 0; i < 3; i++) generatePassword(passwordLength),
    ];
    return 'UUID v4:\n${uuids.join('\n')}\n\n随机密码（$passwordLength 位）：\n${passwords.join('\n')}';
  }
}
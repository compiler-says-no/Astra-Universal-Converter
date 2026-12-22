import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 哈希 / HMAC / CRC32 工具（纯 Dart、离线）。
class TextHashes {
  TextHashes._();

  static const List<String> algorithms = ['MD5', 'SHA-1', 'SHA-256', 'SHA-512'];

  static String hashBytes(Uint8List data, String algorithm) {
    final name = algorithm.toUpperCase().replaceAll('_', '-');
    switch (name) {
      case 'MD5':
        return md5.convert(data).toString();
      case 'SHA-1':
      case 'SHA1':
        return sha1.convert(data).toString();
      case 'SHA-256':
      case 'SHA256':
        return sha256.convert(data).toString();
      case 'SHA-512':
      case 'SHA512':
        return sha512.convert(data).toString();
      default:
        throw FormatException('不支持的哈希算法：$algorithm');
    }
  }

  static String hashText(String text, String algorithm) =>
      hashBytes(Uint8List.fromList(utf8.encode(text)), algorithm);

  static String hmacSha256Bytes(Uint8List data, String key) {
    final mac = Hmac(sha256, utf8.encode(key));
    return mac.convert(data).toString();
  }

  static String hmacSha256Text(String text, String key) =>
      hmacSha256Bytes(Uint8List.fromList(utf8.encode(text)), key);

  static final List<int> _crcTable = _buildCrcTable();

  static List<int> _buildCrcTable() {
    final table = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
      }
      table[i] = c & 0xFFFFFFFF;
    }
    return table;
  }

  static int crc32Bytes(Uint8List data) {
    var crc = 0xFFFFFFFF;
    for (final byte in data) {
      crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  /// 返回 8 位小写十六进制 CRC32 校验值。
  static String crc32Text(String text) =>
      crc32Bytes(Uint8List.fromList(utf8.encode(text)))
          .toRadixString(16)
          .padLeft(8, '0');
}
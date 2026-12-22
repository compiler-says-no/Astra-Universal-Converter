import 'dart:convert';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/text/sm4.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gbk_codec/gbk_codec.dart';

String _hexBytes(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _fromHex(String hex) {
  final out = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    out.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return Uint8List.fromList(out);
}

String _cp1252Decode(List<int> bytes) {
  const map = {
    0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026,
    0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160,
    0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019,
    0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
    0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153,
    0x9E: 0x017E, 0x9F: 0x0178,
  };
  return String.fromCharCodes(bytes.map((b) => map[b] ?? b));
}

// --- 固定的 1024 位 RSA 测试密钥（仅用于测试，使用 openssl 生成） ---

const String _spkiPublicKey = '''-----BEGIN PUBLIC KEY-----
MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDWVrBIqABzUjK1GEL4t/2xqHA6
yS1sltD20HhggLUH5MsJwpfgKrNojL4hALvLBV1H5cxl2H6BeC+GicoN+FnL+CWt
uRTfyET8uG33mewMWa2q6teQYHCxQRzvVP8geu4+sHB5TZH9CcBkaLWfpUAp9iWE
V0Tivfa7++XrCH8S0wIDAQAB
-----END PUBLIC KEY-----''';
const String _pkcs1PublicKey = '''-----BEGIN RSA PUBLIC KEY-----
MIGJAoGBANZWsEioAHNSMrUYQvi3/bGocDrJLWyW0PbQeGCAtQfkywnCl+Aqs2iM
viEAu8sFXUflzGXYfoF4L4aJyg34Wcv4Ja25FN/IRPy4bfeZ7AxZrarq15BgcLFB
HO9U/yB67j6wcHlNkf0JwGRotZ+lQCn2JYRXROK99rv75esIfxLTAgMBAAE=
-----END RSA PUBLIC KEY-----''';
const String _pkcs8PrivateKey = '''-----BEGIN PRIVATE KEY-----
MIICeQIBADANBgkqhkiG9w0BAQEFAASCAmMwggJfAgEAAoGBANZWsEioAHNSMrUY
Qvi3/bGocDrJLWyW0PbQeGCAtQfkywnCl+Aqs2iMviEAu8sFXUflzGXYfoF4L4aJ
yg34Wcv4Ja25FN/IRPy4bfeZ7AxZrarq15BgcLFBHO9U/yB67j6wcHlNkf0JwGRo
tZ+lQCn2JYRXROK99rv75esIfxLTAgMBAAECgYEArzKCu5DfdWPt4MrpCyZRryLw
QYzpnUYVnnk+vBrYXpBsShkOTYR5y26nhpBz7/n9imRS07jHhwp3RnBggVTMCAdm
hj37iqBg0JyAqLS1YvWguS/CS71L7DLuad53vUOsjn7fYo0BsUumqB1HDJaw3dDK
WpIpsOWFFWEgPc4b8fECQQDrPT2UU8qtXbLJAGOVjDqq62CWGJo3nwSyRcNDzv47
R2avSCEMWV7p0FsJoHf9Fg1cflXQjVLTuU4hO4NvQqdLAkEA6UE9sMMf+P/9rB29
vWD2euBJzZUdgr6x2oo1jIwV5x52k0viHnB1HZKD1dxqdk8bf3f/g46UA6d2pXRf
/SnlmQJBAIe1XMElVdeOJoYu40RzEaVpBN+SceWEp4DxHiUQVTp9ho+4XNhy9n6M
5Pg4ywAGqM6jU35tCUt7q8cgPkMBgOECQQDMunidFwaPFJDgatJI0DxGqWndyY23
XgzY1goeLC5lRvWoXyg+s1H3/Ms+AFJpORHXlcls/M2pT2jx2+0MVaOxAkEA4oTa
+dR+dnM5OMgjplkgWLT4t0RnFE8aNLzwa2Zf5CsytYCXyGuhTH/DuoYNF0CbUnFZ
Ig2bGkKHNo8NQsE81Q==
-----END PRIVATE KEY-----''';
const String _pkcs1PrivateKey = '''-----BEGIN RSA PRIVATE KEY-----
MIICXwIBAAKBgQDWVrBIqABzUjK1GEL4t/2xqHA6yS1sltD20HhggLUH5MsJwpfg
KrNojL4hALvLBV1H5cxl2H6BeC+GicoN+FnL+CWtuRTfyET8uG33mewMWa2q6teQ
YHCxQRzvVP8geu4+sHB5TZH9CcBkaLWfpUAp9iWEV0Tivfa7++XrCH8S0wIDAQAB
AoGBAK8ygruQ33Vj7eDK6QsmUa8i8EGM6Z1GFZ55Prwa2F6QbEoZDk2Eectup4aQ
c+/5/YpkUtO4x4cKd0ZwYIFUzAgHZoY9+4qgYNCcgKi0tWL1oLkvwku9S+wy7mne
d71DrI5+32KNAbFLpqgdRwyWsN3QylqSKbDlhRVhID3OG/HxAkEA6z09lFPKrV2y
yQBjlYw6qutglhiaN58EskXDQ87+O0dmr0ghDFle6dBbCaB3/RYNXH5V0I1S07lO
ITuDb0KnSwJBAOlBPbDDH/j//awdvb1g9nrgSc2VHYK+sdqKNYyMFecedpNL4h5w
dR2Sg9XcanZPG393/4OOlAOndqV0X/0p5ZkCQQCHtVzBJVXXjiaGLuNEcxGlaQTf
knHlhKeA8R4lEFU6fYaPuFzYcvZ+jOT4OMsABqjOo1N+bQlLe6vHID5DAYDhAkEA
zLp4nRcGjxSQ4GrSSNA8Rqlp3cmNt14M2NYKHiwuZUb1qF8oPrNR9/zLPgBSaTkR
15XJbPzNqU9o8dvtDFWjsQJBAOKE2vnUfnZzOTjII6ZZIFi0+LdEZxRPGjS88Gtm
X+QrMrWAl8hroUx/w7qGDRdAm1JxWSINmxpChzaPDULBPNU=
-----END RSA PRIVATE KEY-----''';

void main() {
  group('Base64 / Base32 / Hex', () {
    test('Base64 标准与 URL-safe 往返', () {
      const text = '你好，Astra! +/?=';
      final normal = TextCodecs.base64EncodeText(text);
      expect(TextCodecs.base64DecodeText(normal), text);

      final urlSafe = TextCodecs.base64EncodeText(text, urlSafe: true, padding: false);
      expect(urlSafe.contains('+'), isFalse);
      expect(urlSafe.contains('/'), isFalse);
      expect(urlSafe.contains('='), isFalse);
      expect(TextCodecs.base64DecodeText(urlSafe), text);

      final wrapped = TextCodecs.base64EncodeText('a' * 200, wrap: true);
      expect(wrapped.split('\n').every((line) => line.length <= 76), isTrue);
      expect(TextCodecs.base64DecodeText(wrapped), 'a' * 200);
    });

    test('Base64 兼容 data URI，非法输入报错', () {
      final b64 = TextCodecs.base64EncodeText('hello');
      expect(TextCodecs.base64DecodeText('data:text/plain;base64,$b64'), 'hello');
      expect(() => TextCodecs.base64DecodeText(''), throwsFormatException);
      expect(() => TextCodecs.base64DecodeText('abcde'), throwsFormatException);
      expect(() => TextCodecs.base64DecodeText('!!!!'), throwsFormatException);
    });

    test('Base32 标准向量与往返', () {
      expect(TextCodecs.base32EncodeText('foo'), 'MZXW6===');
      expect(TextCodecs.base32EncodeText('foobar'), 'MZXW6YTBOI======');
      expect(TextCodecs.base32DecodeText('MZXW6==='), 'foo');
      expect(TextCodecs.base32DecodeText('mzxw6ytboi======'), 'foobar');
      expect(TextCodecs.base32EncodeText('中文测试', padding: false).contains('='), isFalse);
      expect(
        TextCodecs.base32DecodeText(TextCodecs.base32EncodeText('中文测试')),
        '中文测试',
      );
      expect(() => TextCodecs.base32DecodeText('MZXW1==='), throwsFormatException);
      expect(() => TextCodecs.base32DecodeText('  '), throwsFormatException);
    });

    test('Hex 编码与解码（含分隔符、大小写、错误输入）', () {
      expect(TextCodecs.hexEncodeText('中文'), 'e4b8ade69687');
      expect(TextCodecs.hexEncodeText('AB', upper: true), '4142');
      expect(TextCodecs.hexDecodeText('E4 B8 AD E6 96 87'), '中文');
      expect(TextCodecs.hexDecodeText('0x41:42'), 'AB');
      expect(() => TextCodecs.hexDecodeText('abc'), throwsFormatException);
      expect(() => TextCodecs.hexDecodeText('zz'), throwsFormatException);
      expect(() => TextCodecs.hexDecodeText(''), throwsFormatException);
    });
  });

  group('URL / HTML / Unicode / Quoted-printable', () {
    test('URL 百分号编解码', () {
      const text = '你好 世界&a=1';
      expect(TextCodecs.urlEncodeText(text), '%E4%BD%A0%E5%A5%BD%20%E4%B8%96%E7%95%8C%26a%3D1');
      expect(TextCodecs.urlDecodeText('%E4%BD%A0%E5%A5%BD%20%E4%B8%96%E7%95%8C%26a%3D1'), text);
      const url = 'https://example.com/中文?q=你好&x=1';
      expect(TextCodecs.urlDecodeText(TextCodecs.urlEncodeText(url, componentOnly: false), componentOnly: false), url);
      expect(TextCodecs.urlEncodeText(url, componentOnly: false), contains('https://example.com/'));
      expect(() => TextCodecs.urlDecodeText('%E4%B8'), throwsFormatException);
    });

    test('HTML 实体编解码', () {
      const raw = '<a href="x">中文 & \'单引号\'</a>';
      final encoded = TextCodecs.htmlEncodeText(raw);
      expect(encoded, contains('&lt;'));
      expect(encoded, contains('&amp;'));
      expect(TextCodecs.htmlDecodeText(encoded), raw);
      expect(TextCodecs.htmlDecodeText('&#x4E2D;&#25991;'), '中文');
      final ascii = TextCodecs.htmlEncodeText('中文', encodeNonAscii: true);
      expect(ascii, '&#x4E2D;&#x6587;');
      expect(TextCodecs.htmlDecodeText(ascii), '中文');
    });

    test('Unicode 转义与反转义', () {
      const text = '中文😀ABC';
      final escaped = TextCodecs.unicodeEscape(text);
      expect(escaped, r'\u4E2D\u6587\uD83D\uDE00ABC');
      expect(TextCodecs.unicodeUnescape(escaped), text);
      expect(TextCodecs.unicodeUnescape(r'\u{1F600}'), '😀');
      expect(TextCodecs.unicodeUnescape(r'\U00004E2D'), '中');
      expect(TextCodecs.unicodeEscape('AB', asciiOnly: false), r'\u0041\u0042');
    });

    test('Quoted-printable 一行不超过 76 字符且可还原', () {
      final text = 'Hello 世界 = test\twith spaces and a very long line ${'中文abc' * 40}';
      final encoded = TextCodecs.quotedPrintableEncode(text);
      for (final line in encoded.split('\r\n')) {
        expect(line.length, lessThanOrEqualTo(76));
      }
      expect(encoded.contains('=3D'), isTrue);
      expect(encoded.contains('=E4=B8=AD'), isTrue);
      final decoded = TextCodecs.quotedPrintableDecode(encoded).replaceAll('\r\n', '\n');
      expect(decoded, text);
      expect(TextCodecs.quotedPrintableDecode('a=\nb'), 'ab');
      expect(TextCodecs.quotedPrintableDecode('=41=42'), 'AB');
    });
  });

  group('ROT13 / 凯撒、全角半角、大小写', () {
    test('ROT13 与凯撒移位', () {
      expect(TextCodecs.caesar('Hello, World!', 13), 'Uryyb, Jbeyq!');
      expect(TextCodecs.caesar('Uryyb, Jbeyq!', 13, decrypt: true), 'Hello, World!');
      expect(TextCodecs.caesar('abc XYZ', 3), 'def ABC');
      expect(TextCodecs.caesar('def ABC', 3, decrypt: true), 'abc XYZ');
      expect(TextCodecs.caesar('abc', -3), 'xyz');
      expect(TextCodecs.caesar('中文123', 13), '中文123');
    });

    test('全角与半角互转', () {
      expect(TextCodecs.toHalfwidth('ＡＢＣ１２３　中文！'), 'ABC123 中文!');
      expect(TextCodecs.toFullwidth('ABC123 中文!'), 'ＡＢＣ１２３　中文！');
      expect(TextCodecs.toHalfwidth(TextCodecs.toFullwidth('hello, world!')), 'hello, world!');
    });

    test('大小写转换', () {
      expect(TextCodecs.changeCase('Hello World', 'upper'), 'HELLO WORLD');
      expect(TextCodecs.changeCase('Hello World', 'lower'), 'hello world');
      expect(TextCodecs.changeCase('hELLo wORLD foo', 'title'), 'Hello World Foo');
      expect(() => TextCodecs.changeCase('x', 'unknown'), throwsFormatException);
    });
  });

  group('自动识别编码与乱码修复', () {
    test('字节编码报告显示 BOM、UTF-8 / GBK 判定', () {
      final utf8Bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('你好')]);
      final report = TextCodecs.detectBytesReport(utf8Bom);
      expect(report, contains('UTF-8 BOM'));
      expect(report, contains('推荐编码：UTF-8 BOM'));
      expect(report, contains('你好'));

      final gbk = Uint8List.fromList(gbk_bytes.encode('中文'));
      final gbkReport = TextCodecs.detectBytesReport(gbk);
      expect(gbkReport, contains('合法 UTF-8：否'));
      expect(gbkReport, contains('推荐编码：GBK'));
      expect(gbkReport, contains('可解码为 GBK：是'));

      final ascii = TextCodecs.detectBytesReport(Uint8List.fromList(utf8.encode('abc')));
      expect(ascii, contains('合法 UTF-8：是'));
      expect(ascii, contains('推荐编码：UTF-8'));
    });

    test('文本编码特征判断', () {
      expect(TextCodecs.detectTextEncodingReport('abc123'), contains('纯 ASCII'));
      final gbkOk = TextCodecs.detectTextEncodingReport('中文测试');
      expect(gbkOk, contains('能否完整表示为 GBK：是'));
      final emoji = TextCodecs.detectTextEncodingReport('中文😀');
      expect(emoji, contains('能否完整表示为 GBK：否'));
      final garbled = TextCodecs.detectTextEncodingReport(latin1.decode(utf8.encode('中文测试')));
      expect(garbled, contains('疑似乱码'));
    });

    test('乱码修复：UTF-8 被当 Latin-1 / Windows-1252 / GBK 读取', () {
      const original = '中文测试';
      final latin = latin1.decode(utf8.encode(original));
      final r1 = TextCodecs.fixMojibake(latin);
      expect(r1.changed, isTrue);
      expect(r1.text, original);

      final cp1252 = _cp1252Decode(utf8.encode(original));
      final r2 = TextCodecs.fixMojibake(cp1252);
      expect(r2.changed, isTrue);
      expect(r2.text, original);

      final gbkGarbled = gbk_bytes.decode(utf8.encode(original));
      final r3 = TextCodecs.fixMojibake(gbkGarbled);
      expect(r3.changed, isTrue);
      expect(r3.text, original);
    });

    test('乱码修复：正常文本保持不变、空输入报错', () {
      final normal = TextCodecs.fixMojibake('这是一段正常的中文文本。');
      expect(normal.changed, isFalse);
      expect(normal.text, '这是一段正常的中文文本。');
      final ascii = TextCodecs.fixMojibake('hello world');
      expect(ascii.changed, isFalse);
      expect(() => TextCodecs.fixMojibake(''), throwsFormatException);
    });
  });

  group('哈希 / HMAC / CRC32', () {
    test('MD5 / SHA-1 / SHA-256 / SHA-512 标准向量', () {
      expect(TextHashes.hashText('abc', 'MD5'), '900150983cd24fb0d6963f7d28e17f72');
      expect(TextHashes.hashText('abc', 'SHA-1'), 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(
        TextHashes.hashText('abc', 'SHA-256'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        TextHashes.hashText('', 'SHA-512'),
        'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce'
        '47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
      );
      expect(() => TextHashes.hashText('abc', 'SHA-3'), throwsFormatException);
      expect(TextHashes.hashText('中文', 'sha-256'), TextHashes.hashText('中文', 'SHA-256'));
    });

    test('HMAC-SHA256 RFC 4231 向量', () {
      expect(
        TextHashes.hmacSha256Text('what do ya want for nothing?', 'Jefe'),
        '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
      );
      expect(TextHashes.hmacSha256Text('abc', ''), isNot(TextHashes.hmacSha256Text('abc', 'k')));
    });

    test('CRC32 标准向量', () {
      expect(TextHashes.crc32Text('123456789'), 'cbf43926');
      expect(TextHashes.crc32Text(''), '00000000');
      expect(TextHashes.crc32Bytes(Uint8List.fromList([0, 1, 2])).toRadixString(16), isNotEmpty);
    });
  });

  group('对称加密', () {
    test('AES-256-GCM 口令加解密、错误口令与篡改检测', () {
      const plain = '机密内容：中文 + emoji 😀';
      final encrypted = TextCrypto.aesGcmEncrypt(plain, 'p@ssw0rd');
      expect(encrypted.startsWith(TextCrypto.aesGcmPrefix), isTrue);
      expect(encrypted.contains(plain), isFalse);
      // 相同明文每次密文不同（随机盐/IV）。
      expect(TextCrypto.aesGcmEncrypt(plain, 'p@ssw0rd'), isNot(encrypted));
      expect(TextCrypto.aesGcmDecrypt(encrypted, 'p@ssw0rd'), plain);
      expect(() => TextCrypto.aesGcmDecrypt(encrypted, 'wrong'), throwsFormatException);
      // 篡改密文。
      final body = encrypted.substring(TextCrypto.aesGcmPrefix.length);
      final bytes = base64Decode(body);
      bytes[bytes.length - 1] ^= 0x01;
      final tampered = '${TextCrypto.aesGcmPrefix}${base64Encode(bytes)}';
      expect(() => TextCrypto.aesGcmDecrypt(tampered, 'p@ssw0rd'), throwsFormatException);
      expect(() => TextCrypto.aesGcmEncrypt('x', ''), throwsFormatException);
      expect(() => TextCrypto.aesGcmDecrypt('bad', 'p'), throwsFormatException);
    });

    test('AES-CBC 密钥 + IV 加解密（AES-128/192/256、hex 密钥）', () {
      const plain = 'hello 世界';
      final key16 = '0123456789abcdef';
      final iv = 'fedcba9876543210';
      for (final key in [key16, '0123456789abcdef01234567', '0123456789abcdef0123456789abcdef']) {
        final encrypted = TextCrypto.aesCbcEncrypt(plain, key, iv);
        expect(TextCrypto.aesCbcDecrypt(encrypted, key, iv), plain);
      }
      final hexKey = 'hex:${_hexBytes(utf8.encode(key16))}';
      final encryptedHex = TextCrypto.aesCbcEncrypt(plain, hexKey, iv);
      expect(TextCrypto.aesCbcDecrypt(encryptedHex, key16, iv), plain);
      expect(() => TextCrypto.aesCbcDecrypt(encryptedHex, '1234567890abcdef', iv), throwsFormatException);
      expect(() => TextCrypto.aesCbcEncrypt(plain, 'short', iv), throwsFormatException);
      expect(() => TextCrypto.aesCbcEncrypt(plain, key16, 'short'), throwsFormatException);
      expect(() => TextCrypto.aesCbcDecrypt('not-base64', key16, iv), throwsFormatException);
      expect(() => TextCrypto.aesCbcDecrypt(base64Encode([1, 2, 3]), key16, iv), throwsFormatException);
    });

    test('ChaCha20-Poly1305 口令加解密与错误口令', () {
      const plain = 'chacha 测试内容';
      final encrypted = TextCrypto.chachaEncrypt(plain, 'secret');
      expect(encrypted.startsWith(TextCrypto.chachaPrefix), isTrue);
      expect(TextCrypto.chachaDecrypt(encrypted, 'secret'), plain);
      expect(() => TextCrypto.chachaDecrypt(encrypted, 'Secret'), throwsFormatException);
      expect(() => TextCrypto.chachaDecrypt('ChaCha20-Poly1305:v1:AAAA', 'secret'), throwsFormatException);
    });

    test('SM4 标准向量（GB/T 32907-2016）', () {
      final key = _fromHex('0123456789abcdeffedcba9876543210');
      final block = _fromHex('0123456789abcdeffedcba9876543210');
      expect(_hexBytes(Sm4.encryptBlock(key, block)), '681edf34d206965e86b3e94f536e4246');
      expect(_hexBytes(Sm4.decryptBlock(key, _fromHex('681edf34d206965e86b3e94f536e4246'))),
          '0123456789abcdeffedcba9876543210');
      // 连续多轮加密后仍能通过反向解密还原。
      var current = block;
      for (var i = 0; i < 100; i++) {
        current = Sm4.encryptBlock(key, current);
      }
      for (var i = 0; i < 100; i++) {
        current = Sm4.decryptBlock(key, current);
      }
      expect(_hexBytes(current), '0123456789abcdeffedcba9876543210');
      expect(() => Sm4.encryptBlock(_fromHex('00'), block), throwsFormatException);
      expect(() => Sm4.encryptBlock(key, _fromHex('00')), throwsFormatException);
    });

    test('SM4-CBC 加解密、错误密钥与非法密文', () {
      const plain = '国密测试 SM4';
      final key = '0123456789abcdef';
      final iv = 'fedcba9876543210';
      final encrypted = TextCrypto.sm4CbcEncrypt(plain, key, iv);
      expect(TextCrypto.sm4CbcDecrypt(encrypted, key, iv), plain);
      expect(
        TextCrypto.sm4CbcEncrypt(plain, 'hex:${_hexBytes(utf8.encode(key))}', iv),
        encrypted,
      );
      expect(() => TextCrypto.sm4CbcDecrypt(encrypted, 'abcdef0123456789', iv), throwsFormatException);
      expect(() => TextCrypto.sm4CbcEncrypt(plain, 'short', iv), throwsFormatException);
      expect(() => TextCrypto.sm4CbcDecrypt('AAAA', key, iv), throwsFormatException);
      expect(() => TextCrypto.sm4CbcDecrypt(encrypted, 'short', iv), throwsFormatException);
    });
  });

  group('RSA（PEM 导入，OAEP-SHA256 / PSS-SHA256）', () {
    test('PKCS#1 / PKCS#8 / SPKI 四种 PEM 均可解析并互通', () {
      const message = 'RSA 测试消息 hello';
      final spki = _spkiPublicKey;
      final pkcs1Pub = _pkcs1PublicKey;
      final pkcs8 = _pkcs8PrivateKey;
      final pkcs1Priv = _pkcs1PrivateKey;

      final cipherSpki = TextCrypto.rsaEncrypt(spki, message);
      expect(TextCrypto.rsaDecrypt(pkcs8, cipherSpki), message);
      expect(TextCrypto.rsaDecrypt(pkcs1Priv, cipherSpki), message);

      final cipherPkcs1 = TextCrypto.rsaEncrypt(pkcs1Pub, message);
      expect(TextCrypto.rsaDecrypt(pkcs8, cipherPkcs1), message);

      final signature = TextCrypto.rsaSign(pkcs8, message);
      expect(TextCrypto.rsaVerify(spki, message, signature), isTrue);
      expect(TextCrypto.rsaVerify(pkcs1Pub, message, signature), isTrue);
      expect(TextCrypto.rsaVerify(spki, '被改过的消息', signature), isFalse);

      final signature2 = TextCrypto.rsaSign(pkcs1Priv, message);
      expect(TextCrypto.rsaVerify(spki, message, signature2), isTrue);
      // PSS 带随机盐，每次签名不同。
      expect(signature2, isNot(signature));
    });

    test('错误输入有明确报错', () {
      final spki = _spkiPublicKey;
      final pkcs8 = _pkcs8PrivateKey;

      expect(() => TextCrypto.rsaEncrypt('not a pem', 'x'), throwsFormatException);
      expect(() => TextCrypto.rsaEncrypt(pkcs8, 'x'), throwsFormatException);
      expect(() => TextCrypto.rsaDecrypt(spki, base64Encode([1, 2, 3])), throwsFormatException);
      expect(
        () => TextCrypto.rsaEncrypt(spki, 'a' * 200),
        throwsFormatException,
      );
      expect(() => TextCrypto.rsaDecrypt(pkcs8, '***'), throwsFormatException);
      expect(() => TextCrypto.rsaVerify(spki, 'msg', 'not-base64!!'), throwsFormatException);
      expect(
        () => TextCrypto.parseRsaPrivateKeyPem(
          '-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----',
        ),
        throwsFormatException,
      );
      expect(
        () => TextCrypto.parseRsaPublicKeyPem(
          '-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----',
        ),
        throwsFormatException,
      );
    });
  });

  group('JWT 解码、UUID 与随机密码', () {
    test('JWT 解析 Header / Payload，提示未校验签名', () {
      String enc(Map<String, dynamic> map) =>
          base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
      final token = '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': '123', 'name': '中文'})}.sig';
      final decoded = TextCodecs.jwtDecode(token);
      expect(decoded, contains('"alg": "HS256"'));
      expect(decoded, contains('"sub": "123"'));
      expect(decoded, contains('中文'));
      expect(decoded, contains('未校验'));
      expect(decoded, contains('sig'));
      // 两段无签名也支持。
      expect(TextCodecs.jwtDecode('${enc({'a': 1})}.${enc({'b': 2})}'), contains('（无）'));
      expect(() => TextCodecs.jwtDecode('not-a-jwt'), throwsFormatException);
      expect(() => TextCodecs.jwtDecode('a.b.c.d'), throwsFormatException);
      expect(() => TextCodecs.jwtDecode('!!!.???'), throwsFormatException);
    });

    test('UUID v4 格式与随机性', () {
      final uuids = TextCodecs.generateUuids(20);
      expect(uuids.length, 20);
      expect(uuids.toSet().length, 20);
      final pattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      for (final uuid in uuids) {
        expect(pattern.hasMatch(uuid), isTrue, reason: uuid);
      }
    });

    test('随机密码长度、字符集与边界', () {
      for (final length in [8, 16, 20, 32]) {
        final pwd = TextCodecs.generatePassword(length);
        expect(pwd.length, length);
        expect(RegExp(r'[A-Z]').hasMatch(pwd), isTrue);
        expect(RegExp(r'[a-z]').hasMatch(pwd), isTrue);
        expect(RegExp(r'[0-9]').hasMatch(pwd), isTrue);
        expect(RegExp(r'[^A-Za-z0-9]').hasMatch(pwd), isTrue);
      }
      final digitsOnly = TextCodecs.generatePassword(12, upper: false, lower: false, symbols: false);
      expect(RegExp(r'^\d+$').hasMatch(digitsOnly), isTrue);
      expect(TextCodecs.generatePassword(16), isNot(TextCodecs.generatePassword(16)));
      expect(() => TextCodecs.generatePassword(3), throwsFormatException);
      expect(
        () => TextCodecs.generatePassword(10, upper: false, lower: false, digits: false, symbols: false),
        throwsFormatException,
      );
      final creds = TextCodecs.generateCredentials(passwordLength: 24);
      expect(creds, contains('UUID v4'));
      expect(creds.split('\n').where((l) => l.length == 24).length, 3);
    });
  });
}
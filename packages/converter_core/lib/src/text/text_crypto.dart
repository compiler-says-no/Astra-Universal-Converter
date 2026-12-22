import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'crypto_primitives.dart';
import 'sm4.dart';

/// RSA 公钥（模数 n、指数 e）。
class RsaPublicKey {
  const RsaPublicKey(this.n, this.e);

  final BigInt n;
  final BigInt e;
}

/// RSA 私钥（模数 n、私钥指数 d、素因子 p / q）。
class RsaPrivateKey {
  const RsaPrivateKey(this.n, this.d, this.p, this.q);

  final BigInt n;
  final BigInt d;
  final BigInt p;
  final BigInt q;
}

/// 文本加解密工具（离线、纯 Dart）：AES-GCM / AES-CBC / ChaCha20-Poly1305 / SM4-CBC / RSA。
///
/// 口令类算法使用 PBKDF2-HMAC-SHA256（100000 次）派生密钥，随机盐与 IV 打包在结果中；
/// CBC 类算法使用显式密钥与 IV，输出标准 Base64 密文，便于与其他工具互通。
class TextCrypto {
  TextCrypto._();

  static const int _pbkdf2Iterations = 100000;
  static const String aesGcmPrefix = 'AES-GCM:v1:';
  static const String chachaPrefix = 'ChaCha20-Poly1305:v1:';

  static final Random _secureRandom = Random.secure();

  static Uint8List _randomBytes(int length) {
    return Uint8List.fromList(
      List<int>.generate(length, (_) => _secureRandom.nextInt(256)),
    );
  }

  static Uint8List deriveKey(String password, Uint8List salt, int keyLength) {
    return Pbkdf2.deriveSha256(
      Uint8List.fromList(utf8.encode(password)),
      salt,
      _pbkdf2Iterations,
      keyLength,
    );
  }

  // ---------------------------------------------------------------------------
  // AES-256-GCM（口令）
  // ---------------------------------------------------------------------------

  static String aesGcmEncrypt(String plaintext, String password) {
    if (password.isEmpty) {
      throw const FormatException('请输入加密口令。');
    }
    final salt = _randomBytes(16);
    final iv = _randomBytes(12);
    final key = deriveKey(password, salt, 32);
    final out = AesGcmCipher.encrypt(
      key,
      iv,
      Uint8List.fromList(utf8.encode(plaintext)),
    ); // 密文 + 16 字节认证标签
    final packed = Uint8List.fromList([...salt, ...iv, ...out]);
    return '$aesGcmPrefix${base64Encode(packed)}';
  }

  static String aesGcmDecrypt(String ciphertext, String password) {
    if (password.isEmpty) {
      throw const FormatException('请输入解密口令。');
    }
    final packed = _unpackEnvelope(ciphertext, aesGcmPrefix, 'AES-GCM', 16 + 12 + 16);
    final salt = Uint8List.sublistView(packed, 0, 16);
    final iv = Uint8List.sublistView(packed, 16, 28);
    final data = Uint8List.sublistView(packed, 28);
    final key = deriveKey(password, salt, 32);
    try {
      final out = AesGcmCipher.decrypt(key, iv, Uint8List.fromList(data));
      return _utf8OrThrow(out);
    } catch (error) {
      if (error is FormatException) rethrow;
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
  }

  // ---------------------------------------------------------------------------
  // AES-CBC（密钥 + IV，PKCS7）
  // ---------------------------------------------------------------------------

  static String aesCbcEncrypt(String plaintext, String keyInput, String ivInput) {
    final key = parseKeyMaterial(keyInput, const [16, 24, 32], '密钥');
    final iv = parseKeyMaterial(ivInput, const [16], 'IV');
    final bytes = _pkcs7Pad(Uint8List.fromList(utf8.encode(plaintext)), 16);
    final aes = AesCipher(key);
    final out = Uint8List(bytes.length);
    var block = Uint8List.fromList(iv);
    for (var offset = 0; offset < bytes.length; offset += 16) {
      final input = Uint8List(16);
      for (var i = 0; i < 16; i++) {
        input[i] = bytes[offset + i] ^ block[i];
      }
      final encrypted = aes.encryptBlock(input);
      out.setRange(offset, offset + 16, encrypted);
      block = encrypted;
    }
    return base64Encode(out);
  }

  static String aesCbcDecrypt(String ciphertext, String keyInput, String ivInput) {
    final key = parseKeyMaterial(keyInput, const [16, 24, 32], '密钥');
    final iv = parseKeyMaterial(ivInput, const [16], 'IV');
    final data = _base64Strict(ciphertext, 'AES-CBC 密文');
    if (data.isEmpty || data.length % 16 != 0) {
      throw const FormatException('密文长度不正确：AES-CBC 密文长度必须是 16 字节的倍数。');
    }
    try {
      final aes = AesCipher(key);
      final out = Uint8List(data.length);
      var previous = Uint8List.fromList(iv);
      for (var offset = 0; offset < data.length; offset += 16) {
        final block = Uint8List.sublistView(data, offset, offset + 16);
        final decrypted = aes.decryptBlock(Uint8List.fromList(block));
        for (var i = 0; i < 16; i++) {
          out[offset + i] = decrypted[i] ^ previous[i];
        }
        previous = Uint8List.fromList(block);
      }
      return _utf8OrThrow(_pkcs7Unpad(out, 16));
    } catch (error) {
      if (error is FormatException) rethrow;
      throw const FormatException('解密失败：密钥或 IV 不正确，或密文已损坏。');
    }
  }

  // ---------------------------------------------------------------------------
  // ChaCha20-Poly1305（口令）
  // ---------------------------------------------------------------------------

  static String chachaEncrypt(String plaintext, String password) {
    if (password.isEmpty) {
      throw const FormatException('请输入加密口令。');
    }
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = deriveKey(password, salt, 32);
    final out = ChaCha20Poly1305Cipher.encrypt(
      key,
      nonce,
      Uint8List.fromList(utf8.encode(plaintext)),
    );
    final packed = Uint8List.fromList([...salt, ...nonce, ...out]);
    return '$chachaPrefix${base64Encode(packed)}';
  }

  static String chachaDecrypt(String ciphertext, String password) {
    if (password.isEmpty) {
      throw const FormatException('请输入解密口令。');
    }
    final packed = _unpackEnvelope(ciphertext, chachaPrefix, 'ChaCha20-Poly1305', 16 + 12 + 16);
    final salt = Uint8List.sublistView(packed, 0, 16);
    final nonce = Uint8List.sublistView(packed, 16, 28);
    final data = Uint8List.sublistView(packed, 28);
    final key = deriveKey(password, salt, 32);
    try {
      final out = ChaCha20Poly1305Cipher.decrypt(key, nonce, Uint8List.fromList(data));
      return _utf8OrThrow(out);
    } catch (error) {
      if (error is FormatException) rethrow;
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
  }

  // ---------------------------------------------------------------------------
  // SM4-CBC（密钥 16 字节 + IV 16 字节，PKCS7）
  // ---------------------------------------------------------------------------

  static String sm4CbcEncrypt(String plaintext, String keyInput, String ivInput) {
    final key = parseKeyMaterial(keyInput, const [16], 'SM4 密钥');
    final iv = parseKeyMaterial(ivInput, const [16], 'SM4 IV');
    final padded = _pkcs7Pad(Uint8List.fromList(utf8.encode(plaintext)), 16);
    final out = Uint8List(padded.length);
    var previous = iv;
    for (var offset = 0; offset < padded.length; offset += 16) {
      final block = Uint8List(16);
      for (var i = 0; i < 16; i++) {
        block[i] = padded[offset + i] ^ previous[i];
      }
      final encrypted = Sm4.encryptBlock(key, block);
      out.setRange(offset, offset + 16, encrypted);
      previous = encrypted;
    }
    return base64Encode(out);
  }

  static String sm4CbcDecrypt(String ciphertext, String keyInput, String ivInput) {
    final key = parseKeyMaterial(keyInput, const [16], 'SM4 密钥');
    final iv = parseKeyMaterial(ivInput, const [16], 'SM4 IV');
    final data = _base64Strict(ciphertext, 'SM4-CBC 密文');
    if (data.isEmpty || data.length % 16 != 0) {
      throw const FormatException('密文长度不正确：SM4-CBC 密文长度必须是 16 字节的倍数。');
    }
    try {
      final out = Uint8List(data.length);
      var previous = iv;
      for (var offset = 0; offset < data.length; offset += 16) {
        final block = Uint8List.sublistView(data, offset, offset + 16);
        final decrypted = Sm4.decryptBlock(key, block);
        for (var i = 0; i < 16; i++) {
          out[offset + i] = decrypted[i] ^ previous[i];
        }
        previous = block;
      }
      return _utf8OrThrow(_pkcs7Unpad(out, 16));
    } catch (error) {
      if (error is FormatException) rethrow;
      throw const FormatException('解密失败：密钥或 IV 不正确，或密文已损坏。');
    }
  }

  // ---------------------------------------------------------------------------
  // 通用辅助
  // ---------------------------------------------------------------------------

  /// 解析密钥 / IV：直接输入字符（UTF-8 字节）或 `hex:` / `0x` 前缀的十六进制。
  static Uint8List parseKeyMaterial(
    String raw,
    List<int> allowedLengths,
    String label,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw FormatException('请输入$label。');
    }
    String allowedText() => allowedLengths
        .map((l) => l == 16 ? '16（AES-128）' : l == 24 ? '24（AES-192）' : l == 32 ? '32（AES-256）' : '$l')
        .join(' / ');
    Uint8List fromHex(String hex) {
      if (hex.isEmpty || hex.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex)) {
        throw FormatException('$label 的十六进制格式不正确。');
      }
      final bytes = <int>[];
      for (var i = 0; i < hex.length; i += 2) {
        bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
      }
      return Uint8List.fromList(bytes);
    }

    Uint8List? candidate;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('hex:')) {
      candidate = fromHex(trimmed.substring(4));
    } else if (lower.startsWith('0x')) {
      candidate = fromHex(trimmed.substring(2));
    }
    if (candidate != null) {
      if (!allowedLengths.contains(candidate.length)) {
        throw FormatException('$label 长度应为 ${allowedText()} 字节，当前为 ${candidate.length} 字节。');
      }
      return candidate;
    }
    final utf8Bytes = Uint8List.fromList(utf8.encode(trimmed));
    if (allowedLengths.contains(utf8Bytes.length)) return utf8Bytes;
    if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(trimmed) && trimmed.length.isEven) {
      final hexBytes = fromHex(trimmed);
      if (allowedLengths.contains(hexBytes.length)) return hexBytes;
    }
    throw FormatException(
      '$label 长度应为 ${allowedText()} 字节；也可以使用 hex: 开头的十六进制。当前 UTF-8 长度为 ${utf8Bytes.length} 字节。',
    );
  }

  static Uint8List _unpackEnvelope(
    String input,
    String prefix,
    String name,
    int minLength,
  ) {
    var text = input.trim();
    if (!text.startsWith(prefix)) {
      throw FormatException('密文格式不正确：$name 密文应以 $prefix 开头（请粘贴加密时的完整输出）。');
    }
    text = text.substring(prefix.length);
    final packed = _base64Strict(text, '$name 密文');
    if (packed.length < minLength) {
      throw const FormatException('密文长度不足，可能复制不完整。');
    }
    return packed;
  }

  static Uint8List _base64Strict(String input, String label) {
    final cleaned = input.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) {
      throw FormatException('请先输入$label。');
    }
    var normalized = cleaned.replaceAll('-', '+').replaceAll('_', '/');
    final mod = normalized.length % 4;
    if (mod == 1) throw FormatException('$label 不是有效的 Base64。');
    if (mod > 0) normalized = normalized.padRight(normalized.length + (4 - mod), '=');
    try {
      return base64Decode(normalized);
    } catch (_) {
      throw FormatException('$label 不是有效的 Base64。');
    }
  }

  static Uint8List _pkcs7Pad(Uint8List data, int blockSize) {
    final pad = blockSize - (data.length % blockSize);
    return Uint8List.fromList([...data, ...List<int>.filled(pad, pad)]);
  }

  static Uint8List _pkcs7Unpad(Uint8List data, int blockSize) {
    if (data.isEmpty || data.length % blockSize != 0) {
      throw const FormatException('解密失败：密钥或 IV 不正确，或密文已损坏。');
    }
    final pad = data.last;
    if (pad < 1 || pad > blockSize) {
      throw const FormatException('解密失败：密钥或 IV 不正确，或密文已损坏。');
    }
    for (var i = data.length - pad; i < data.length; i++) {
      if (data[i] != pad) {
        throw const FormatException('解密失败：密钥或 IV 不正确，或密文已损坏。');
      }
    }
    return Uint8List.sublistView(data, 0, data.length - pad);
  }

  static String _utf8OrThrow(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('解密后的内容不是有效的 UTF-8 文本，可能密钥不正确或原数据不是文本。');
    }
  }

  // ---------------------------------------------------------------------------
  // RSA（OAEP-SHA256 加解密 / PSS-SHA256 签名验签，PEM 密钥）
  // ---------------------------------------------------------------------------

  static Uint8List _sha256(List<int> data) => Uint8List.fromList(crypto.sha256.convert(data).bytes);

  static Uint8List _mgf1(Uint8List seed, int length) {
    final output = BytesBuilder(copy: false);
    var counter = 0;
    while (output.length < length) {
      final input = Uint8List(seed.length + 4)
        ..setRange(0, seed.length, seed)
        ..[seed.length] = (counter >> 24) & 0xFF
        ..[seed.length + 1] = (counter >> 16) & 0xFF
        ..[seed.length + 2] = (counter >> 8) & 0xFF
        ..[seed.length + 3] = counter & 0xFF;
      output.add(_sha256(input));
      counter++;
    }
    return Uint8List.fromList(output.toBytes().sublist(0, length));
  }

  static Uint8List _xor(List<int> a, List<int> b) {
    final out = Uint8List(a.length);
    for (var i = 0; i < a.length; i++) {
      out[i] = (a[i] ^ b[i]) & 0xFF;
    }
    return out;
  }

  static BigInt _bytesToBigInt(List<int> bytes) {
    var value = BigInt.zero;
    for (final byte in bytes) {
      value = (value << 8) | BigInt.from(byte & 0xFF);
    }
    return value;
  }

  static Uint8List _bigIntToBytes(BigInt value, int length) {
    final out = Uint8List(length);
    var remaining = value;
    final mask = BigInt.from(0xFF);
    for (var i = length - 1; i >= 0; i--) {
      out[i] = (remaining & mask).toInt();
      remaining >>= 8;
    }
    if (remaining != BigInt.zero) {
      throw const FormatException('RSA 运算结果超出模长范围。');
    }
    return out;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static String rsaEncrypt(String publicKeyPem, String plaintext) {
    final publicKey = parseRsaPublicKeyPem(publicKeyPem);
    final k = (publicKey.n.bitLength + 7) ~/ 8;
    const hLen = 32;
    if (k < 2 * hLen + 2) {
      throw const FormatException('RSA 密钥长度不足，无法进行 OAEP-SHA256 加密。');
    }
    final data = Uint8List.fromList(utf8.encode(plaintext));
    final maxBytes = k - 2 * hLen - 2;
    if (data.length > maxBytes) {
      throw FormatException(
        '明文过长：当前公钥单次最多加密 $maxBytes 字节（OAEP-SHA256），请缩短内容或使用对称加密。',
      );
    }
    final db = Uint8List(k - hLen - 1);
    db.setRange(0, hLen, _sha256(const []));
    final dbLength = db.length;
    db[dbLength - data.length - 1] = 0x01;
    db.setRange(dbLength - data.length, dbLength, data);
    final seed = _randomBytes(hLen);
    final dbMask = _mgf1(seed, dbLength);
    final maskedDb = _xor(db, dbMask);
    final seedMask = _mgf1(maskedDb, hLen);
    final maskedSeed = _xor(seed, seedMask);
    final em = Uint8List(k);
    em[0] = 0;
    em.setRange(1, 1 + hLen, maskedSeed);
    em.setRange(1 + hLen, k, maskedDb);
    final encrypted = _bytesToBigInt(em).modPow(publicKey.e, publicKey.n);
    return base64Encode(_bigIntToBytes(encrypted, k));
  }

  static String rsaDecrypt(String privateKeyPem, String ciphertextBase64) {
    final privateKey = parseRsaPrivateKeyPem(privateKeyPem);
    final k = (privateKey.n.bitLength + 7) ~/ 8;
    const hLen = 32;
    if (k < 2 * hLen + 2) {
      throw const FormatException('RSA 密钥长度不足，无法进行 OAEP-SHA256 解密。');
    }
    final data = _base64Strict(ciphertextBase64, 'RSA 密文');
    if (data.length != k) {
      throw const FormatException('RSA 解密失败：私钥不匹配，或密文已损坏。');
    }
    final value = _bytesToBigInt(data);
    if (value >= privateKey.n) {
      throw const FormatException('RSA 解密失败：私钥不匹配，或密文已损坏。');
    }
    final em = _bigIntToBytes(value.modPow(privateKey.d, privateKey.n), k);
    if (em[0] != 0) {
      throw const FormatException('RSA 解密失败：私钥不匹配，或密文已损坏。');
    }
    final maskedSeed = Uint8List.sublistView(em, 1, 1 + hLen);
    final maskedDb = Uint8List.sublistView(em, 1 + hLen);
    final seedMask = _mgf1(maskedDb, hLen);
    final seed = _xor(maskedSeed, seedMask);
    final dbMask = _mgf1(seed, maskedDb.length);
    final db = _xor(maskedDb, dbMask);
    final lHash = _sha256(const []);
    if (!_constantTimeEquals(Uint8List.sublistView(db, 0, hLen), lHash)) {
      throw const FormatException('RSA 解密失败：私钥不匹配，或密文已损坏。');
    }
    var index = hLen;
    while (index < db.length && db[index] == 0) {
      index++;
    }
    if (index >= db.length || db[index] != 0x01) {
      throw const FormatException('RSA 解密失败：私钥不匹配，或密文已损坏。');
    }
    final message = Uint8List.fromList(Uint8List.sublistView(db, index + 1));
    return _utf8OrThrow(message);
  }

  static String rsaSign(String privateKeyPem, String message) {
    final privateKey = parseRsaPrivateKeyPem(privateKeyPem);
    final emBits = privateKey.n.bitLength - 1;
    final emLength = (emBits + 7) ~/ 8;
    const hLen = 32;
    const saltLength = 32;
    if (emLength < hLen + saltLength + 2) {
      throw const FormatException('RSA 密钥长度不足，无法进行 PSS-SHA256 签名。');
    }
    final mHash = _sha256(utf8.encode(message));
    final salt = _randomBytes(saltLength);
    final mPrime = Uint8List(8 + hLen + saltLength);
    mPrime.setRange(8, 8 + hLen, mHash);
    mPrime.setRange(8 + hLen, 8 + hLen + saltLength, salt);
    final h = _sha256(mPrime);
    final dbLength = emLength - hLen - 1;
    final db = Uint8List(dbLength);
    db[dbLength - saltLength - 1] = 0x01;
    db.setRange(dbLength - saltLength, dbLength, salt);
    final dbMask = _mgf1(h, dbLength);
    final maskedDb = _xor(db, dbMask);
    final unusedBits = 8 * emLength - emBits;
    if (unusedBits > 0) {
      maskedDb[0] &= 0xFF >> unusedBits;
    }
    final em = Uint8List(emLength);
    em.setRange(0, dbLength, maskedDb);
    em.setRange(dbLength, dbLength + hLen, h);
    em[emLength - 1] = 0xBC;
    final k = (privateKey.n.bitLength + 7) ~/ 8;
    final signature = _bytesToBigInt(em).modPow(privateKey.d, privateKey.n);
    return base64Encode(_bigIntToBytes(signature, k));
  }

  static bool rsaVerify(String publicKeyPem, String message, String signatureBase64) {
    final publicKey = parseRsaPublicKeyPem(publicKeyPem);
    final signature = _base64Strict(signatureBase64, 'RSA 签名');
    final k = (publicKey.n.bitLength + 7) ~/ 8;
    final emBits = publicKey.n.bitLength - 1;
    final emLength = (emBits + 7) ~/ 8;
    const hLen = 32;
    const saltLength = 32;
    if (emLength < hLen + saltLength + 2 || signature.length != k) {
      return false;
    }
    final value = _bytesToBigInt(signature);
    if (value >= publicKey.n) return false;
    final m = value.modPow(publicKey.e, publicKey.n);
    final mBytes = _bigIntToBytes(m, k);
    if (k > emLength) {
      for (var i = 0; i < k - emLength; i++) {
        if (mBytes[i] != 0) return false;
      }
    }
    final em = Uint8List.sublistView(mBytes, k - emLength);
    if (em[emLength - 1] != 0xBC) return false;
    final dbLength = emLength - hLen - 1;
    final maskedDb = Uint8List.fromList(Uint8List.sublistView(em, 0, dbLength));
    final h = Uint8List.fromList(Uint8List.sublistView(em, dbLength, dbLength + hLen));
    final unusedBits = 8 * emLength - emBits;
    if (unusedBits > 0) {
      final forbidden = 0xFF << (8 - unusedBits) & 0xFF;
      if ((maskedDb[0] & forbidden) != 0) return false;
    }
    final dbMask = _mgf1(h, dbLength);
    final db = _xor(maskedDb, dbMask);
    if (unusedBits > 0) {
      db[0] &= 0xFF >> unusedBits;
    }
    for (var i = 0; i < dbLength - saltLength - 1; i++) {
      if (db[i] != 0) return false;
    }
    if (db[dbLength - saltLength - 1] != 0x01) return false;
    final salt = Uint8List.fromList(Uint8List.sublistView(db, dbLength - saltLength, dbLength));
    final mHash = _sha256(utf8.encode(message));
    final mPrime = Uint8List(8 + hLen + saltLength);
    mPrime.setRange(8, 8 + hLen, mHash);
    mPrime.setRange(8 + hLen, 8 + hLen + saltLength, salt);
    return _constantTimeEquals(_sha256(mPrime), h);
  }

  static RsaPublicKey parseRsaPublicKeyPem(String pem) {
    final parsed = _parsePem(pem, const ['PUBLIC KEY', 'RSA PUBLIC KEY']);
    final root = _parseDer(parsed.bytes);
    if (root.tag != 0x30) {
      throw const FormatException('公钥 PEM 内容不是有效的 DER 结构。');
    }
    _DerNode keySequence;
    if (parsed.label == 'RSA PUBLIC KEY') {
      keySequence = root;
    } else {
      // SubjectPublicKeyInfo: SEQUENCE { AlgorithmIdentifier, BIT STRING }
      final children = root.children;
      if (children == null || children.length < 2 || children[1].tag != 0x03) {
        throw const FormatException('公钥 PEM 不是有效的 SubjectPublicKeyInfo 结构。');
      }
      final bits = children[1].value;
      if (bits.isEmpty) {
        throw const FormatException('公钥 PEM 内容为空。');
      }
      keySequence = _parseDer(Uint8List.sublistView(bits, 1));
    }
    final parts = keySequence.children;
    if (keySequence.tag != 0x30 ||
        parts == null ||
        parts.length < 2 ||
        parts[0].tag != 0x02 ||
        parts[1].tag != 0x02) {
      throw const FormatException('公钥 PEM 不是有效的 RSA 公钥。');
    }
    final n = _bigIntFromNode(parts[0]);
    final e = _bigIntFromNode(parts[1]);
    return RsaPublicKey(n, e);
  }

  static RsaPrivateKey parseRsaPrivateKeyPem(String pem) {
    final parsed = _parsePem(pem, const ['PRIVATE KEY', 'RSA PRIVATE KEY']);
    var sequence = _parseDer(parsed.bytes);
    if (parsed.label == 'PRIVATE KEY') {
      // PKCS#8: SEQUENCE { version, AlgorithmIdentifier, OCTET STRING { RSAPrivateKey } }
      final children = sequence.children;
      if (children == null || children.length < 3 || children[2].tag != 0x04) {
        throw const FormatException('私钥 PEM 不是有效的 PKCS#8 结构。');
      }
      sequence = _parseDer(children[2].value);
    }
    final parts = sequence.children;
    if (sequence.tag != 0x30 || parts == null || parts.length < 9) {
      throw const FormatException('私钥 PEM 不是有效的 RSA 私钥。');
    }
    final n = _bigIntFromNode(parts[1]);
    final d = _bigIntFromNode(parts[3]);
    final p = _bigIntFromNode(parts[4]);
    final q = _bigIntFromNode(parts[5]);
    return RsaPrivateKey(n, d, p, q);
  }

  static ({String label, Uint8List bytes}) _parsePem(
    String pem,
    List<String> allowedLabels,
  ) {
    final text = pem.trim();
    if (text.contains('BEGIN ENCRYPTED PRIVATE KEY')) {
      throw const FormatException('暂不支持带口令的加密私钥，请先导出未加密的 PKCS#8 / PKCS#1 私钥。');
    }
    final match = RegExp(
      r'-----BEGIN ([A-Z0-9 ]+)-----([\s\S]*?)-----END \1-----',
    ).firstMatch(text);
    if (match == null) {
      throw const FormatException('未找到有效的 PEM 密钥：需要以 -----BEGIN ...----- 开头、-----END ...----- 结尾。');
    }
    final label = match.group(1)!.trim();
    if (label == 'CERTIFICATE') {
      throw const FormatException('请粘贴公钥而不是证书：可用 openssl x509 -pubkey -noout 从证书导出公钥。');
    }
    final isPublicLabel = label == 'PUBLIC KEY' || label == 'RSA PUBLIC KEY';
    final isPrivateLabel = label == 'PRIVATE KEY' || label == 'RSA PRIVATE KEY';
    if (!allowedLabels.contains(label)) {
      if (allowedLabels.contains('PRIVATE KEY') && isPublicLabel) {
        throw const FormatException('这里需要私钥（PRIVATE KEY），但粘贴的是公钥。');
      }
      if (allowedLabels.contains('PUBLIC KEY') && isPrivateLabel) {
        throw const FormatException('这里需要公钥（PUBLIC KEY），但粘贴的是私钥。');
      }
      throw FormatException('不支持的 PEM 类型：$label。支持 PUBLIC KEY / RSA PUBLIC KEY / PRIVATE KEY / RSA PRIVATE KEY。');
    }
    final body = match.group(2)!.replaceAll(RegExp(r'\s+'), '');
    try {
      return (label: label, bytes: Uint8List.fromList(base64Decode(body)));
    } catch (_) {
      throw const FormatException('PEM 内容不是有效的 Base64。');
    }
  }

  static BigInt _bigIntFromNode(_DerNode node) {
    var bytes = node.value;
    while (bytes.isNotEmpty && bytes[0] == 0) {
      bytes = Uint8List.sublistView(bytes, 1);
    }
    if (bytes.isEmpty) return BigInt.zero;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return BigInt.parse(hex, radix: 16);
  }

  static _DerNode _parseDer(Uint8List data, [int start = 0]) {
    if (start + 2 > data.length) {
      throw const FormatException('PEM 内的 DER 数据不完整。');
    }
    final tag = data[start];
    var offset = start + 1;
    final firstLength = data[offset++];
    int length;
    if (firstLength & 0x80 == 0) {
      length = firstLength;
    } else {
      final count = firstLength & 0x7F;
      if (count == 0 || count > 4 || offset + count > data.length) {
        throw const FormatException('PEM 内的 DER 长度字段不合法。');
      }
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | data[offset++];
      }
    }
    if (offset + length > data.length) {
      throw const FormatException('PEM 内的 DER 数据长度超出范围。');
    }
    final contentStart = offset;
    final end = offset + length;
    List<_DerNode>? children;
    if (tag & 0x20 != 0) {
      children = <_DerNode>[];
      var cursor = contentStart;
      while (cursor < end) {
        final child = _parseDer(data, cursor);
        children.add(child);
        cursor = child.nextOffset;
      }
    }
    return _DerNode(
      tag,
      Uint8List.sublistView(data, contentStart, end),
      children,
      end,
    );
  }
}

class _DerNode {
  _DerNode(this.tag, this.value, this.children, this.nextOffset);

  final int tag;
  final Uint8List value;
  final List<_DerNode>? children;
  final int nextOffset;
}
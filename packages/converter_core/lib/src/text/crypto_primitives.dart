import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

// ---------------------------------------------------------------------------
// 通用
// ---------------------------------------------------------------------------

Uint8List _xorBytes(List<int> a, List<int> b) {
  final out = Uint8List(a.length);
  for (var i = 0; i < a.length; i++) {
    out[i] = (a[i] ^ b[i]) & 0xFF;
  }
  return out;
}

int _rotl8(int x, int n) => ((x << n) | (x >>> (8 - n))) & 0xFF;

int _gmul(int a, int b) {
  var x = a & 0xFF;
  var y = b & 0xFF;
  var product = 0;
  for (var i = 0; i < 8; i++) {
    if ((y & 1) != 0) product ^= x;
    final high = x & 0x80;
    x = (x << 1) & 0xFF;
    if (high != 0) x ^= 0x1B;
    y >>= 1;
  }
  return product;
}

// ---------------------------------------------------------------------------
// AES（128 / 192 / 256）分组密码，纯 Dart 实现（FIPS-197）
// ---------------------------------------------------------------------------

List<int> _buildAesSbox() {
  final inverse = List<int>.filled(256, 0);
  for (var a = 1; a < 256; a++) {
    var result = 1;
    var base = a;
    var exp = 254;
    while (exp > 0) {
      if ((exp & 1) != 0) result = _gmul(result, base);
      base = _gmul(base, base);
      exp >>= 1;
    }
    inverse[a] = result;
  }
  final sbox = List<int>.filled(256, 0);
  for (var x = 0; x < 256; x++) {
    final y = inverse[x];
    sbox[x] = y ^
        _rotl8(y, 1) ^
        _rotl8(y, 2) ^
        _rotl8(y, 3) ^
        _rotl8(y, 4) ^
        0x63;
  }
  return sbox;
}

final List<int> _aesSbox = _buildAesSbox();
final List<int> _aesInvSbox = () {
  final inv = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    inv[_aesSbox[i]] = i;
  }
  return inv;
}();

class AesCipher {
  AesCipher(Uint8List key) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError('AES 密钥必须为 16 / 24 / 32 字节');
    }
    _nk = key.length ~/ 4;
    _nr = _nk + 6;
    _roundKeys = _expandKey(key);
  }

  late final int _nk;
  late final int _nr;
  late final List<List<int>> _roundKeys;

  List<List<int>> _expandKey(Uint8List key) {
    final totalWords = 4 * (_nr + 1);
    final words = List<List<int>>.generate(totalWords, (_) => List<int>.filled(4, 0));
    for (var i = 0; i < _nk; i++) {
      words[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]];
    }
    var rcon = 1;
    for (var i = _nk; i < totalWords; i++) {
      var temp = List<int>.from(words[i - 1]);
      if (i % _nk == 0) {
        temp = [
          _aesSbox[temp[1]] ^ rcon,
          _aesSbox[temp[2]],
          _aesSbox[temp[3]],
          _aesSbox[temp[0]],
        ];
        rcon = _gmul(rcon, 2);
      } else if (_nk > 6 && i % _nk == 4) {
        temp = temp.map((b) => _aesSbox[b]).toList();
      }
      words[i] = [
        for (var j = 0; j < 4; j++) words[i - _nk][j] ^ temp[j],
      ];
    }
    return words;
  }

  void _addRoundKey(List<int> state, int round) {
    for (var c = 0; c < 4; c++) {
      final word = _roundKeys[round * 4 + c];
      for (var r = 0; r < 4; r++) {
        state[c * 4 + r] ^= word[r];
      }
    }
  }

  List<int> _subBytes(List<int> state, List<int> box) =>
      [for (final b in state) box[b]];

  List<int> _shiftRows(List<int> state, {bool inverse = false}) {
    final out = List<int>.filled(16, 0);
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        final sourceColumn = inverse ? (c - r + 4) % 4 : (c + r) % 4;
        out[c * 4 + r] = state[sourceColumn * 4 + r];
      }
    }
    return out;
  }

  List<int> _mixColumns(List<int> state, {bool inverse = false}) {
    final out = List<int>.filled(16, 0);
    for (var c = 0; c < 4; c++) {
      final a0 = state[c * 4];
      final a1 = state[c * 4 + 1];
      final a2 = state[c * 4 + 2];
      final a3 = state[c * 4 + 3];
      if (!inverse) {
        out[c * 4] = _gmul(a0, 2) ^ _gmul(a1, 3) ^ a2 ^ a3;
        out[c * 4 + 1] = a0 ^ _gmul(a1, 2) ^ _gmul(a2, 3) ^ a3;
        out[c * 4 + 2] = a0 ^ a1 ^ _gmul(a2, 2) ^ _gmul(a3, 3);
        out[c * 4 + 3] = _gmul(a0, 3) ^ a1 ^ a2 ^ _gmul(a3, 2);
      } else {
        out[c * 4] = _gmul(a0, 0x0e) ^ _gmul(a1, 0x0b) ^ _gmul(a2, 0x0d) ^ _gmul(a3, 0x09);
        out[c * 4 + 1] = _gmul(a0, 0x09) ^ _gmul(a1, 0x0e) ^ _gmul(a2, 0x0b) ^ _gmul(a3, 0x0d);
        out[c * 4 + 2] = _gmul(a0, 0x0d) ^ _gmul(a1, 0x09) ^ _gmul(a2, 0x0e) ^ _gmul(a3, 0x0b);
        out[c * 4 + 3] = _gmul(a0, 0x0b) ^ _gmul(a1, 0x0d) ^ _gmul(a2, 0x09) ^ _gmul(a3, 0x0e);
      }
    }
    return out;
  }

  Uint8List encryptBlock(Uint8List block) {
    if (block.length != 16) throw ArgumentError('AES 分组必须为 16 字节');
    var state = List<int>.from(block);
    _addRoundKey(state, 0);
    for (var round = 1; round < _nr; round++) {
      state = _subBytes(state, _aesSbox);
      state = _shiftRows(state);
      state = _mixColumns(state);
      final copy = List<int>.from(state);
      _addRoundKey(copy, round);
      state = copy;
    }
    state = _subBytes(state, _aesSbox);
    state = _shiftRows(state);
    final copy = List<int>.from(state);
    _addRoundKey(copy, _nr);
    return Uint8List.fromList(copy);
  }

  Uint8List decryptBlock(Uint8List block) {
    if (block.length != 16) throw ArgumentError('AES 分组必须为 16 字节');
    var state = List<int>.from(block);
    _addRoundKey(state, _nr);
    for (var round = _nr - 1; round >= 1; round--) {
      state = _shiftRows(state, inverse: true);
      state = _subBytes(state, _aesInvSbox);
      final copy = List<int>.from(state);
      _addRoundKey(copy, round);
      state = _mixColumns(copy, inverse: true);
    }
    state = _shiftRows(state, inverse: true);
    state = _subBytes(state, _aesInvSbox);
    final copy = List<int>.from(state);
    _addRoundKey(copy, 0);
    return Uint8List.fromList(copy);
  }
}

// ---------------------------------------------------------------------------
// AES-GCM（12 字节 IV，128 位认证标签，无 AAD）
// ---------------------------------------------------------------------------

List<int> _inc32(List<int> counter) {
  final out = List<int>.from(counter);
  for (var i = 15; i >= 12; i--) {
    out[i] = (out[i] + 1) & 0xFF;
    if (out[i] != 0) break;
  }
  return out;
}

List<int> _gf128Mul(List<int> x, List<int> y) {
  final z = List<int>.filled(16, 0);
  final v = List<int>.from(y);
  for (var i = 0; i < 128; i++) {
    if (((x[i >> 3] >> (7 - (i & 7))) & 1) != 0) {
      for (var j = 0; j < 16; j++) {
        z[j] ^= v[j];
      }
    }
    final lsb = v[15] & 1;
    for (var j = 15; j > 0; j--) {
      v[j] = ((v[j] >> 1) | ((v[j - 1] & 1) << 7)) & 0xFF;
    }
    v[0] = (v[0] >> 1) & 0xFF;
    if (lsb != 0) v[0] ^= 0xE1;
  }
  return z;
}

class AesGcmCipher {
  static Uint8List _ctr(AesCipher aes, List<int> initialCounter, Uint8List input) {
    final out = Uint8List(input.length);
    var counter = List<int>.from(initialCounter);
    for (var offset = 0; offset < input.length; offset += 16) {
      counter = _inc32(counter);
      final keystream = aes.encryptBlock(Uint8List.fromList(counter));
      final chunk = min(16, input.length - offset);
      for (var i = 0; i < chunk; i++) {
        out[offset + i] = input[offset + i] ^ keystream[i];
      }
    }
    return out;
  }

  static List<int> _ghash(List<int> h, List<int> ciphertext) {
    final x = List<int>.filled(16, 0);
    void process(List<int> block) {
      for (var i = 0; i < 16; i++) {
        x[i] ^= block[i];
      }
      final product = _gf128Mul(x, h);
      x.setAll(0, product);
    }

    for (var offset = 0; offset < ciphertext.length; offset += 16) {
      final block = List<int>.filled(16, 0);
      final end = min(offset + 16, ciphertext.length);
      for (var i = offset; i < end; i++) {
        block[i - offset] = ciphertext[i];
      }
      process(block);
    }
    final lengthBlock = List<int>.filled(16, 0);
    var bitLength = ciphertext.length * 8;
    for (var i = 15; i >= 8; i--) {
      lengthBlock[i] = bitLength & 0xFF;
      bitLength >>= 8;
    }
    process(lengthBlock);
    return x;
  }

  static Uint8List _computeTag(
    AesCipher aes,
    List<int> h,
    List<int> j0,
    Uint8List ciphertext,
  ) {
    final mask = aes.encryptBlock(Uint8List.fromList(j0));
    final ghash = _ghash(h, ciphertext);
    return _xorBytes(mask, ghash);
  }

  static Uint8List encrypt(Uint8List key, Uint8List iv12, Uint8List plaintext) {
    if (iv12.length != 12) throw ArgumentError('GCM IV 必须为 12 字节');
    final aes = AesCipher(key);
    final h = aes.encryptBlock(Uint8List(16));
    final j0 = <int>[...iv12, 0, 0, 0, 1];
    final ciphertext = _ctr(aes, j0, plaintext);
    final tag = _computeTag(aes, h, j0, ciphertext);
    return Uint8List.fromList([...ciphertext, ...tag]);
  }

  static Uint8List decrypt(Uint8List key, Uint8List iv12, Uint8List ciphertextWithTag) {
    if (iv12.length != 12) throw ArgumentError('GCM IV 必须为 12 字节');
    if (ciphertextWithTag.length < 16) {
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
    final ciphertext = Uint8List.sublistView(
      ciphertextWithTag,
      0,
      ciphertextWithTag.length - 16,
    );
    final tag = Uint8List.sublistView(ciphertextWithTag, ciphertextWithTag.length - 16);
    final aes = AesCipher(key);
    final h = aes.encryptBlock(Uint8List(16));
    final j0 = <int>[...iv12, 0, 0, 0, 1];
    final expected = _computeTag(aes, h, j0, ciphertext);
    var diff = 0;
    for (var i = 0; i < 16; i++) {
      diff |= expected[i] ^ tag[i];
    }
    if (diff != 0) {
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
    return _ctr(aes, j0, ciphertext);
  }
}

// ---------------------------------------------------------------------------
// ChaCha20-Poly1305（RFC 8439）
// ---------------------------------------------------------------------------

int _rotl32(int x, int n) => ((x << n) | (x >>> (32 - n))) & 0xFFFFFFFF;

void _quarterRound(List<int> x, int a, int b, int c, int d) {
  x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
  x[d] = _rotl32(x[d] ^ x[a], 16);
  x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
  x[b] = _rotl32(x[b] ^ x[c], 12);
  x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
  x[d] = _rotl32(x[d] ^ x[a], 8);
  x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
  x[b] = _rotl32(x[b] ^ x[c], 7);
}

Uint8List _chacha20Block(Uint8List key32, int counter, Uint8List nonce12) {
  final state = List<int>.filled(16, 0);
  state[0] = 0x61707865;
  state[1] = 0x3320646E;
  state[2] = 0x79622D32;
  state[3] = 0x6B206574;
  for (var i = 0; i < 8; i++) {
    state[4 + i] = key32[4 * i] |
        (key32[4 * i + 1] << 8) |
        (key32[4 * i + 2] << 16) |
        (key32[4 * i + 3] << 24);
  }
  state[12] = counter & 0xFFFFFFFF;
  for (var i = 0; i < 3; i++) {
    state[13 + i] = nonce12[4 * i] |
        (nonce12[4 * i + 1] << 8) |
        (nonce12[4 * i + 2] << 16) |
        (nonce12[4 * i + 3] << 24);
  }
  final working = List<int>.from(state);
  for (var i = 0; i < 10; i++) {
    _quarterRound(working, 0, 4, 8, 12);
    _quarterRound(working, 1, 5, 9, 13);
    _quarterRound(working, 2, 6, 10, 14);
    _quarterRound(working, 3, 7, 11, 15);
    _quarterRound(working, 0, 5, 10, 15);
    _quarterRound(working, 1, 6, 11, 12);
    _quarterRound(working, 2, 7, 8, 13);
    _quarterRound(working, 3, 4, 9, 14);
  }
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    final word = (working[i] + state[i]) & 0xFFFFFFFF;
    out[4 * i] = word & 0xFF;
    out[4 * i + 1] = (word >> 8) & 0xFF;
    out[4 * i + 2] = (word >> 16) & 0xFF;
    out[4 * i + 3] = (word >> 24) & 0xFF;
  }
  return out;
}

BigInt _poly1305LittleEndianToBig(List<int> bytes) {
  var value = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}

Uint8List _poly1305Mac(Uint8List key32, Uint8List message) {
  final rBytes = Uint8List.fromList(key32.sublist(0, 16));
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;
  final r = _poly1305LittleEndianToBig(rBytes);
  final s = _poly1305LittleEndianToBig(key32.sublist(16, 32));
  final prime = (BigInt.one << 130) - BigInt.from(5);
  var accumulator = BigInt.zero;
  for (var offset = 0; offset < message.length; offset += 16) {
    final end = min(offset + 16, message.length);
    final chunk = message.sublist(offset, end);
    var number = _poly1305LittleEndianToBig(chunk);
    number += BigInt.one << (8 * chunk.length);
    accumulator = ((accumulator + number) * r) % prime;
  }
  final tag = (accumulator + s) % (BigInt.one << 128);
  final out = Uint8List(16);
  var value = tag;
  final mask = BigInt.from(0xFF);
  for (var i = 0; i < 16; i++) {
    out[i] = (value & mask).toInt();
    value >>= 8;
  }
  return out;
}

Uint8List _chacha20Xor(Uint8List key32, Uint8List nonce12, Uint8List input) {
  final out = Uint8List(input.length);
  var counter = 1;
  for (var offset = 0; offset < input.length; offset += 64) {
    final keystream = _chacha20Block(key32, counter, nonce12);
    counter++;
    final chunk = min(64, input.length - offset);
    for (var i = 0; i < chunk; i++) {
      out[offset + i] = input[offset + i] ^ keystream[i];
    }
  }
  return out;
}

class ChaCha20Poly1305Cipher {
  static Uint8List _macData(Uint8List aad, Uint8List ciphertext) {
    final builder = BytesBuilder(copy: false);
    builder.add(aad);
    if (aad.length % 16 != 0) {
      builder.add(Uint8List(16 - (aad.length % 16)));
    }
    builder.add(ciphertext);
    if (ciphertext.length % 16 != 0) {
      builder.add(Uint8List(16 - (ciphertext.length % 16)));
    }
    final lengths = Uint8List(16);
    var aadLength = aad.length;
    var ctLength = ciphertext.length;
    for (var i = 0; i < 8; i++) {
      lengths[i] = aadLength & 0xFF;
      aadLength >>= 8;
      lengths[8 + i] = ctLength & 0xFF;
      ctLength >>= 8;
    }
    builder.add(lengths);
    return builder.toBytes();
  }

  static Uint8List _tag(
    Uint8List key32,
    Uint8List nonce12,
    Uint8List aad,
    Uint8List ciphertext,
  ) {
    final otk = Uint8List.sublistView(_chacha20Block(key32, 0, nonce12), 0, 32);
    return _poly1305Mac(otk, _macData(aad, ciphertext));
  }

  static Uint8List encrypt(
    Uint8List key32,
    Uint8List nonce12,
    Uint8List plaintext, {
    Uint8List? aad,
  }) {
    if (key32.length != 32) throw ArgumentError('ChaCha20 密钥必须为 32 字节');
    if (nonce12.length != 12) throw ArgumentError('ChaCha20 nonce 必须为 12 字节');
    final ciphertext = _chacha20Xor(key32, nonce12, plaintext);
    final tag = _tag(key32, nonce12, aad ?? Uint8List(0), ciphertext);
    return Uint8List.fromList([...ciphertext, ...tag]);
  }

  static Uint8List decrypt(
    Uint8List key32,
    Uint8List nonce12,
    Uint8List ciphertextWithTag, {
    Uint8List? aad,
  }) {
    if (key32.length != 32) throw ArgumentError('ChaCha20 密钥必须为 32 字节');
    if (nonce12.length != 12) throw ArgumentError('ChaCha20 nonce 必须为 12 字节');
    if (ciphertextWithTag.length < 16) {
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
    final ciphertext = Uint8List.sublistView(
      ciphertextWithTag,
      0,
      ciphertextWithTag.length - 16,
    );
    final tag = Uint8List.sublistView(ciphertextWithTag, ciphertextWithTag.length - 16);
    final expected = _tag(key32, nonce12, aad ?? Uint8List(0), ciphertext);
    var diff = 0;
    for (var i = 0; i < 16; i++) {
      diff |= expected[i] ^ tag[i];
    }
    if (diff != 0) {
      throw const FormatException('解密失败：口令错误或密文已损坏。');
    }
    return _chacha20Xor(key32, nonce12, ciphertext);
  }
}

// ---------------------------------------------------------------------------
// PBKDF2-HMAC-SHA256
// ---------------------------------------------------------------------------

class Pbkdf2 {
  static List<int> _sha256(List<int> data) => crypto.sha256.convert(data).bytes;

  static List<int> hmacSha256(List<int> key, List<int> data) {
    var normalizedKey = key;
    if (normalizedKey.length > 64) {
      normalizedKey = _sha256(normalizedKey);
    }
    final keyBlock = Uint8List(64)..setRange(0, normalizedKey.length, normalizedKey);
    final innerPad = Uint8List(64);
    final outerPad = Uint8List(64);
    for (var i = 0; i < 64; i++) {
      innerPad[i] = keyBlock[i] ^ 0x36;
      outerPad[i] = keyBlock[i] ^ 0x5C;
    }
    final inner = _sha256([...innerPad, ...data]);
    return _sha256([...outerPad, ...inner]);
  }

  static Uint8List deriveSha256(
    Uint8List password,
    Uint8List salt,
    int iterations,
    int keyLength,
  ) {
    const hLen = 32;
    final blocks = (keyLength + hLen - 1) ~/ hLen;
    final output = BytesBuilder(copy: false);
    for (var blockIndex = 1; blockIndex <= blocks; blockIndex++) {
      final saltBlock = Uint8List(salt.length + 4)
        ..setRange(0, salt.length, salt)
        ..[salt.length] = (blockIndex >> 24) & 0xFF
        ..[salt.length + 1] = (blockIndex >> 16) & 0xFF
        ..[salt.length + 2] = (blockIndex >> 8) & 0xFF
        ..[salt.length + 3] = blockIndex & 0xFF;
      var u = hmacSha256(password, saltBlock);
      final t = Uint8List.fromList(u);
      for (var iteration = 1; iteration < iterations; iteration++) {
        u = hmacSha256(password, u);
        for (var i = 0; i < hLen; i++) {
          t[i] ^= u[i];
        }
      }
      output.add(t);
    }
    return Uint8List.fromList(output.toBytes().sublist(0, keyLength));
  }
}
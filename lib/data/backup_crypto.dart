/// Passphrase-encrypted backup envelope （备份口令加密）.
///
/// Construction (no extra dependency; `crypto` provides
/// SHA-256/HMAC):
///  * key derivation: PBKDF2-HMAC-SHA256, random 16-byte salt,
///    [backupKdfIterations] iterations, 64 bytes out split into
///    an encryption key and a MAC key;
///  * cipher: ChaCha20 (RFC 8439, 12-byte random nonce,
///    counter 0) — implemented here, ~50 lines, test-vector
///    checked;
///  * integrity: HMAC-SHA256 over salt+nonce+ciphertext
///    (encrypt-then-MAC), verified in constant time before any
///    decryption, so a wrong passphrase or a tampered file is
///    refused whole with a Chinese reason.
///
/// The plaintext is exactly the ordinary backup envelope
/// (buildBackupJson), so decrypting yields a file the existing
/// restore path already validates. The passphrase itself is
/// never stored anywhere.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'webdav_sync.dart' show WebDavException;

const String encryptedBackupKind = 'skylane-backup-encrypted';
const int encryptedBackupVersion = 1;

/// PBKDF2 iterations. Pure-Dart SHA-256 makes OWASP's 600k
/// recommendation a multi-second stall on a phone; 120k keeps
/// unlock around a second while still costing an offline
/// attacker real work per guess. Stored in the envelope so it
/// can be raised later without breaking old files.
const int backupKdfIterations = 120000;

/// Whether [text] is an encrypted backup envelope (cheap sniff
/// for the restore UI: ask for a passphrase before parsing).
bool isEncryptedBackup(String text) {
  final String source = text.startsWith('\uFEFF') ? text.substring(1) : text;
  try {
    final Object? decoded = jsonDecode(source);
    return decoded is Map && decoded['kind'] == encryptedBackupKind;
  } catch (_) {
    return false;
  }
}

/// Encrypts [plainBackupJson] under [passphrase]. Throws
/// [WebDavException] on an empty passphrase (callers treat
/// empty as "no encryption" and never reach here).
String encryptBackupJson(
  String plainBackupJson,
  String passphrase, {
  Random? random,
  int iterations = backupKdfIterations,
}) {
  if (passphrase.isEmpty) {
    throw WebDavException('加密口令不能为空');
  }
  final Random rng = random ?? Random.secure();
  final Uint8List salt =
      Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
  final Uint8List nonce =
      Uint8List.fromList(List<int>.generate(12, (_) => rng.nextInt(256)));
  final Uint8List keys = pbkdf2HmacSha256(
    utf8.encode(passphrase),
    salt,
    iterations,
    64,
  );
  final Uint8List cipherText = chacha20Xor(
    keys.sublist(0, 32),
    nonce,
    0,
    utf8.encode(plainBackupJson),
  );
  final List<int> mac = Hmac(sha256, keys.sublist(32))
      .convert(<int>[...salt, ...nonce, ...cipherText]).bytes;
  return jsonEncode(<String, dynamic>{
    'app': 'SkyLane',
    'kind': encryptedBackupKind,
    'version': encryptedBackupVersion,
    'kdf': <String, dynamic>{
      'name': 'pbkdf2-hmac-sha256',
      'iterations': iterations,
      'salt': base64Encode(salt),
    },
    'cipher': <String, dynamic>{
      'name': 'chacha20-hmac-sha256',
      'nonce': base64Encode(nonce),
    },
    'ciphertext': base64Encode(cipherText),
    'mac': base64Encode(mac),
  });
}

/// Decrypts an envelope produced by [encryptBackupJson] back to
/// the plain backup JSON. Wrong passphrase / tampering / damage
/// all throw [WebDavException] with a user-facing reason;
/// nothing partial is returned.
String decryptBackupJson(String text, String passphrase) {
  if (passphrase.isEmpty) {
    throw WebDavException('请输入备份口令');
  }
  final String source = text.startsWith('\uFEFF') ? text.substring(1) : text;
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } catch (_) {
    throw WebDavException('加密备份文件已损坏，不是完整的 JSON，无法恢复');
  }
  if (decoded is! Map || decoded['kind'] != encryptedBackupKind) {
    throw WebDavException('这不是 SkyLane 的加密备份文件，无法恢复');
  }
  final Object? version = decoded['version'];
  if (version is num && version > encryptedBackupVersion) {
    throw WebDavException('加密备份版本（v${version.toInt()}）比当前 App 新，请先升级 App');
  }
  try {
    final Map<dynamic, dynamic> kdf = decoded['kdf'] as Map;
    final Map<dynamic, dynamic> cipher = decoded['cipher'] as Map;
    final int iterations = (kdf['iterations'] as num).toInt();
    if (iterations < 1 || iterations > 5000000) {
      throw const FormatException('iterations out of range');
    }
    final Uint8List salt = base64Decode(kdf['salt'] as String);
    final Uint8List nonce = base64Decode(cipher['nonce'] as String);
    final Uint8List cipherText = base64Decode(decoded['ciphertext'] as String);
    final Uint8List mac = base64Decode(decoded['mac'] as String);
    if (salt.isEmpty || nonce.length != 12 || mac.length != 32) {
      throw const FormatException('bad field lengths');
    }
    final Uint8List keys = pbkdf2HmacSha256(
      utf8.encode(passphrase),
      salt,
      iterations,
      64,
    );
    final List<int> expected = Hmac(sha256, keys.sublist(32))
        .convert(<int>[...salt, ...nonce, ...cipherText]).bytes;
    if (!_constantTimeEquals(expected, mac)) {
      throw WebDavException('口令不正确，或备份文件已被篡改，无法恢复');
    }
    final Uint8List plain =
        chacha20Xor(keys.sublist(0, 32), nonce, 0, cipherText);
    return utf8.decode(plain);
  } on WebDavException {
    rethrow;
  } catch (_) {
    throw WebDavException('加密备份内容已损坏，无法恢复');
  }
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  int diff = 0;
  for (int i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// PBKDF2-HMAC-SHA256 (RFC 2898). Exported for test vectors.
Uint8List pbkdf2HmacSha256(
  List<int> password,
  List<int> salt,
  int iterations,
  int keyLength,
) {
  final Hmac hmac = Hmac(sha256, password);
  final Uint8List out = Uint8List(keyLength);
  int offset = 0;
  int block = 1;
  while (offset < keyLength) {
    List<int> u = hmac.convert(<int>[
      ...salt,
      (block >> 24) & 0xff,
      (block >> 16) & 0xff,
      (block >> 8) & 0xff,
      block & 0xff,
    ]).bytes;
    final Uint8List t = Uint8List.fromList(u);
    for (int i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (int j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    final int take = min(32, keyLength - offset);
    out.setRange(offset, offset + take, t);
    offset += take;
    block++;
  }
  return out;
}

/// ChaCha20 stream XOR (RFC 8439): 32-byte [key], 12-byte
/// [nonce], initial block [counter]. Exported for test vectors.
Uint8List chacha20Xor(
  List<int> key,
  List<int> nonce,
  int counter,
  List<int> input,
) {
  final Uint32List state = Uint32List(16);
  state[0] = 0x61707865;
  state[1] = 0x3320646e;
  state[2] = 0x79622d32;
  state[3] = 0x6b206574;
  for (int i = 0; i < 8; i++) {
    state[4 + i] = _le32(key, i * 4);
  }
  state[12] = counter & 0xffffffff;
  for (int i = 0; i < 3; i++) {
    state[13 + i] = _le32(nonce, i * 4);
  }
  final Uint8List out = Uint8List(input.length);
  final Uint32List working = Uint32List(16);
  int offset = 0;
  while (offset < input.length) {
    working.setAll(0, state);
    for (int round = 0; round < 10; round++) {
      _quarterRound(working, 0, 4, 8, 12);
      _quarterRound(working, 1, 5, 9, 13);
      _quarterRound(working, 2, 6, 10, 14);
      _quarterRound(working, 3, 7, 11, 15);
      _quarterRound(working, 0, 5, 10, 15);
      _quarterRound(working, 1, 6, 11, 12);
      _quarterRound(working, 2, 7, 8, 13);
      _quarterRound(working, 3, 4, 9, 14);
    }
    for (int i = 0; i < 16; i++) {
      working[i] = (working[i] + state[i]) & 0xffffffff;
    }
    for (int i = 0; i < 64 && offset < input.length; i++, offset++) {
      final int word = working[i ~/ 4];
      final int keyByte = (word >> (8 * (i % 4))) & 0xff;
      out[offset] = input[offset] ^ keyByte;
    }
    state[12] = (state[12] + 1) & 0xffffffff;
  }
  return out;
}

int _le32(List<int> bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

void _quarterRound(Uint32List x, int a, int b, int c, int d) {
  x[a] = (x[a] + x[b]) & 0xffffffff;
  x[d] = _rotl(x[d] ^ x[a], 16);
  x[c] = (x[c] + x[d]) & 0xffffffff;
  x[b] = _rotl(x[b] ^ x[c], 12);
  x[a] = (x[a] + x[b]) & 0xffffffff;
  x[d] = _rotl(x[d] ^ x[a], 8);
  x[c] = (x[c] + x[d]) & 0xffffffff;
  x[b] = _rotl(x[b] ^ x[c], 7);
}

int _rotl(int v, int bits) => ((v << bits) | (v >> (32 - bits))) & 0xffffffff;

/// [encryptBackupJson] on a background isolate: PBKDF2 at
/// [backupKdfIterations] is deliberately expensive and must not
/// freeze the UI thread.
Future<String> encryptBackupJsonAsync(String plain, String passphrase) =>
    Isolate.run(() => encryptBackupJson(plain, passphrase));

/// [decryptBackupJson] on a background isolate (same reason).
/// Errors cross the isolate boundary as [WebDavException] only
/// when sendable; anything else is re-wrapped with its message.
Future<String> decryptBackupJsonAsync(String text, String passphrase) async {
  try {
    return await Isolate.run(() => decryptBackupJson(text, passphrase));
  } on WebDavException {
    rethrow;
  } catch (e) {
    throw WebDavException(e.toString());
  }
}

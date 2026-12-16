library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;

import 'argon2_stub.dart' if (dart.library.js_interop) 'argon2_web.dart';
import 'pbkdf2_stub.dart' if (dart.library.js_interop) 'pbkdf2_web.dart';

const int tagBytes = 16;
const int defaultChunkSize = 1048576;
const int shareIterations = 150000;
const int pinIterations = 100000;

const String _separator = '\u0000';

final _aesGcm = AesGcm.with256bits(nonceLength: 12);
final _random = Random.secure();

class Sealed {
  const Sealed(this.iv, this.ct);

  final String iv;
  final String ct;

  factory Sealed.fromJson(Map<String, dynamic> json) =>
      Sealed(json['iv'] as String, json['ct'] as String);

  Map<String, String> toJson() => {'iv': iv, 'ct': ct};
}

Uint8List randomBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = _random.nextInt(256);
  }
  return out;
}

String toBase64(List<int> bytes) => base64.encode(bytes);

Uint8List fromBase64(String value) {
  var s = value.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = s.length % 4;
  if (remainder == 2) {
    s += '==';
  } else if (remainder == 3) {
    s += '=';
  } else if (remainder == 1) {
    throw FormatException('base64 の長さが不正です');
  }
  return Uint8List.fromList(base64.decode(s));
}

String toBase64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

String fromUtf8(List<int> bytes) => utf8.decode(bytes);

Uint8List concatBytes(List<List<int>> parts) {
  var total = 0;
  for (final p in parts) {
    total += p.length;
  }
  final out = Uint8List(total);
  var offset = 0;
  for (final p in parts) {
    out.setRange(offset, offset + p.length, p);
    offset += p.length;
  }
  return out;
}

bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String newId([int bytes = 12]) => toBase64Url(randomBytes(bytes));

Future<Sealed> seal(List<int> key, List<int> plain) async {
  final iv = randomBytes(12);
  final box = await _aesGcm.encrypt(
    plain,
    secretKey: SecretKey(key),
    nonce: iv,
  );
  return Sealed(
    toBase64(iv),
    toBase64(concatBytes([box.cipherText, box.mac.bytes])),
  );
}

Future<Uint8List> open(List<int> key, Sealed sealed) async {
  final raw = fromBase64(sealed.ct);
  if (raw.length < tagBytes) {
    throw const FormatException('暗号文が短すぎます');
  }
  final box = SecretBox(
    raw.sublist(0, raw.length - tagBytes),
    nonce: fromBase64(sealed.iv),
    mac: Mac(raw.sublist(raw.length - tagBytes)),
  );
  final plain = await _aesGcm.decrypt(box, secretKey: SecretKey(key));
  return Uint8List.fromList(plain);
}

/// 大きさを隠すための切り上げ先（Padmé）。増えるのは最大約 12% で、
/// 同じ段に入る大きさは見分けられない。[minimum] 以下はすべて [minimum] にそろえる。
/// ブラウザ版では 2^32 を超える数にビット演算が使えないので、掛け算と割り算で求める
int paddedLength(int length, {int minimum = 256}) {
  if (length <= minimum) return minimum;
  var e = 0; // floor(log2 length)
  while (_pow2(e + 1) <= length) {
    e++;
  }
  var s = 0; // floor(log2 e)
  while (_pow2(s + 1) <= e) {
    s++;
  }
  final lastBits = e - (s + 1);
  if (lastBits <= 0) return length;
  final step = _pow2(lastBits);
  return ((length + step - 1) ~/ step) * step;
}

int _pow2(int n) {
  var v = 1;
  for (var i = 0; i < n; i++) {
    v *= 2;
  }
  return v;
}

/// 末尾を 0 で埋めて [paddedLength] の段にそろえる（JPEG は終わりの印より後ろを読まない）。
/// [limit] を超えるときは、サーバーの上限に掛からないよう、そこで止める
Uint8List padBytes(List<int> plain, {int limit = 1 << 30, int minimum = 256}) {
  var target = paddedLength(plain.length, minimum: minimum);
  if (target > limit) target = plain.length > limit ? plain.length : limit;
  final out = Uint8List(target);
  out.setRange(0, plain.length, plain);
  return out;
}

/// JSON は末尾の空白を無視して読めるので、空白で段にそろえてから封をする。
/// 古いアプリや共有ページもそのまま読める。[limit] はサーバーが受け取る上限より小さく
Future<Sealed> sealJson(
  List<int> key,
  Object? value, {
  int limit = 360 * 1024,
  int minimum = 256,
}) {
  final raw = utf8Bytes(jsonEncode(value));
  final padded = padBytes(raw, limit: limit, minimum: minimum);
  padded.fillRange(raw.length, padded.length, 0x20);
  return seal(key, padded);
}

Future<Map<String, dynamic>> openJson(List<int> key, Sealed sealed) async {
  final bytes = await open(key, sealed);
  return jsonDecode(fromUtf8(bytes)) as Map<String, dynamic>;
}

/// PIN の記録がどのアカウントの鍵を包んでいるかを、PIN 無しで見分けるための印。
/// 鍵は 32 バイトの乱数なので、この印から鍵は戻せない。
Future<String> keyCheck(List<int> dek) async {
  final digest = await Sha256().hash(
    concatBytes([utf8Bytes('kagi|pin-owner|v1|'), dek]),
  );
  return toBase64(digest.bytes.sublist(0, 16));
}

Future<Uint8List> emailSalt(String email) async {
  final digest = await Sha256().hash(
    utf8Bytes('kagi|v1|${email.trim().toLowerCase()}'),
  );
  return Uint8List.fromList(digest.bytes);
}

class AccountKeys {
  const AccountKeys(this.authKey, this.masterKey);

  final String authKey;

  final Uint8List masterKey;
}

Future<Uint8List> _pbkdf2(
  List<int> password,
  List<int> salt,
  int iterations,
) async {
  final native = platformPbkdf2(password, salt, iterations);
  if (native != null) return native;
  // 端末のアプリでは別のスレッドで計算して、画面が止まらないようにする（Web ではそのまま計算する）
  return compute(_dartPbkdf2, (password, salt, iterations));
}

Future<Uint8List> _dartPbkdf2((List<int>, List<int>, int) args) async {
  final (password, salt, iterations) = args;
  final algorithm = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  );
  final key = await algorithm.deriveKey(
    secretKey: SecretKey(password),
    nonce: salt,
  );
  return Uint8List.fromList(await key.extractBytes());
}

Future<Uint8List> _hkdf(List<int> ikm, List<int> salt, String info) async {
  final algorithm = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final key = await algorithm.deriveKey(
    secretKey: SecretKey(ikm),
    nonce: salt,
    info: utf8Bytes(info),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// パスワードから鍵を作るやり方。
/// v1: PBKDF2-SHA256（12 万回）。前からのアカウント。ログインが通ったら v2 に移す
/// v2: Argon2id（64MiB・3 回）。たくさんのメモリを使うので、GPU などで総当たりしにくい
class KdfParams {
  const KdfParams.pbkdf2(this.iterations)
    : version = 1,
      memoryKiB = 0,
      parallelism = 0;

  const KdfParams.argon2id({
    this.memoryKiB = 65536,
    this.iterations = 3,
    this.parallelism = 1,
  }) : version = 2;

  final int version;
  final int iterations;
  final int memoryKiB;
  final int parallelism;

  /// これから作るアカウント・パスワードに使うもの
  static const current = KdfParams.argon2id();

  bool get isCurrent =>
      version == current.version &&
      memoryKiB >= current.memoryKiB &&
      iterations >= current.iterations;

  /// サーバーの返す kdf（無ければ前からの iterations）から読む。
  /// 弱すぎる値は受け付けない（サーバーが乗っ取られても、弱い作り方に誘導されない）
  factory KdfParams.fromServer(Map<String, dynamic> params) {
    final kdf = params['kdf'];
    if (kdf is Map && (kdf['version'] as num?)?.toInt() == 2) {
      final m = (kdf['memory'] as num?)?.toInt() ?? 0;
      final t = (kdf['iterations'] as num?)?.toInt() ?? 0;
      final p = (kdf['parallelism'] as num?)?.toInt() ?? 0;
      if (m < 19456 || m > 1048576 || t < 1 || t > 10 || p < 1 || p > 4) {
        throw const FormatException('サーバーの鍵の作り方の値が不正です');
      }
      return KdfParams.argon2id(memoryKiB: m, iterations: t, parallelism: p);
    }
    final n =
        ((kdf is Map ? kdf['iterations'] : null) ?? params['iterations'])
            as num?;
    final iterations = n?.toInt() ?? 0;
    if (iterations < 100000) {
      throw const FormatException('サーバーの鍵の作り方の値が不正です');
    }
    return KdfParams.pbkdf2(iterations);
  }

  Map<String, Object> toJson() => version == 2
      ? {
          'version': 2,
          'alg': 'argon2id',
          'memory': memoryKiB,
          'iterations': iterations,
          'parallelism': parallelism,
        }
      : {'version': 1, 'iterations': iterations};
}

Future<AccountKeys> deriveAccountKeys(
  String email,
  String password,
  KdfParams kdf,
) async {
  final Uint8List salt;
  final Uint8List prk;
  if (kdf.version == 2) {
    // v1 と同じパスワードでも別の鍵になるよう、塩も分ける
    final digest = await Sha256().hash(
      utf8Bytes('kagi|v2|${email.trim().toLowerCase()}'),
    );
    salt = Uint8List.fromList(digest.bytes);
    prk = await platformArgon2id(
      password: utf8Bytes(password),
      salt: salt,
      memoryKiB: kdf.memoryKiB,
      iterations: kdf.iterations,
      parallelism: kdf.parallelism,
    );
  } else {
    salt = await emailSalt(email);
    prk = await _pbkdf2(utf8Bytes(password), salt, kdf.iterations);
  }
  final authKey = await _hkdf(prk, salt, 'kagi-auth');
  final masterKey = await _hkdf(prk, salt, 'kagi-master');
  return AccountKeys(toBase64(authKey), masterKey);
}

Future<Uint8List> derivePinKey(
  String pin,
  List<int> salt, [
  int iterations = pinIterations,
]) => _pbkdf2(utf8Bytes(pin), salt, iterations);

/// PIN の鍵（新しい形）: Argon2id。たくさんのメモリを使うので、端末から抜かれても総当たりしにくい。
/// 押すたびに待たせないよう、パスワード（64MiB・3 回）より軽め
const int pinArgonMemoryKiB = 32 * 1024;
const int pinArgonIterations = 2;

Future<Uint8List> derivePinKeyArgon(
  String pin,
  List<int> salt, {
  int memoryKiB = pinArgonMemoryKiB,
  int iterations = pinArgonIterations,
}) {
  final args = (
    utf8Bytes(pin),
    Uint8List.fromList(salt),
    memoryKiB,
    iterations,
  );
  // 端末のアプリでは別のスレッドで計算して、画面を止めない
  return kIsWeb ? _pinArgon(args) : compute(_pinArgon, args);
}

Future<Uint8List> _pinArgon((List<int>, Uint8List, int, int) a) =>
    platformArgon2id(
      password: a.$1,
      salt: a.$2,
      memoryKiB: a.$3,
      iterations: a.$4,
      parallelism: 1,
    );

/// 管理者が決めたメモの合言葉（本文と色）の照合用の印。サーバー（routes/admin.js）と同じ計算
Future<Uint8List> memoTagMark(
  String phrase,
  int color,
  List<int> salt,
  int iterations,
) => _pbkdf2(
  utf8Bytes('kagi-memo-tag|v1|$color|${phrase.trim()}'),
  salt,
  iterations,
);

Future<Uint8List> deriveShareKey(
  String password,
  String secret,
  List<int> salt, [
  int iterations = shareIterations,
]) => _pbkdf2(utf8Bytes('$password$_separator$secret'), salt, iterations);

Uint8List makeFileNonce() => randomBytes(8);

Uint8List chunkNonce(List<int> fileNonce, int index) {
  if (fileNonce.length != 8 || index < 0 || index > 0xffffffff) {
    throw ArgumentError('動画チャンクの nonce または番号が不正です');
  }
  final nonce = Uint8List(12);
  nonce.setRange(0, 8, fileNonce);
  nonce[8] = (index >> 24) & 0xff;
  nonce[9] = (index >> 16) & 0xff;
  nonce[10] = (index >> 8) & 0xff;
  nonce[11] = index & 0xff;
  return nonce;
}

Future<Uint8List> encryptChunk(
  List<int> fileKey,
  List<int> fileNonce,
  int index,
  List<int> plain,
) async {
  final box = await _aesGcm.encrypt(
    plain,
    secretKey: SecretKey(fileKey),
    nonce: chunkNonce(fileNonce, index),
  );
  return concatBytes([box.cipherText, box.mac.bytes]);
}

Future<Uint8List> decryptChunk(
  List<int> fileKey,
  List<int> fileNonce,
  int index,
  Uint8List cipher,
) async {
  if (cipher.length < tagBytes) {
    throw const FormatException('チャンクが短すぎます');
  }
  final box = SecretBox(
    cipher.sublist(0, cipher.length - tagBytes),
    nonce: chunkNonce(fileNonce, index),
    mac: Mac(cipher.sublist(cipher.length - tagBytes)),
  );
  final plain = await _aesGcm.decrypt(box, secretKey: SecretKey(fileKey));
  return Uint8List.fromList(plain);
}

int encryptedSize(int totalSize, int chunkSize) =>
    totalSize + ((totalSize + chunkSize - 1) ~/ chunkSize) * tagBytes;

class ChunkRange {
  const ChunkRange(this.start, this.length, this.plainLength, this.chunks);

  final int start;
  final int length;
  final int plainLength;
  final int chunks;
}

ChunkRange chunkRange(int index, int chunkSize, int totalSize) {
  final chunks = (totalSize + chunkSize - 1) ~/ chunkSize;
  final isLast = index == chunks - 1;
  final plainLength = isLast ? totalSize - index * chunkSize : chunkSize;
  return ChunkRange(
    index * (chunkSize + tagBytes),
    plainLength + tagBytes,
    plainLength,
    chunks,
  );
}

const int recoveryIterations = 120000;

const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

const Map<String, String> _recoveryFixups = {
  '0': 'O',
  '1': 'I',
  '8': 'B',
  '9': 'G',
};

String _base32Encode(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final b in bytes) {
    buffer = (buffer << 8) | b;
    bits += 8;
    while (bits >= 5) {
      out.write(_base32Alphabet[(buffer >> (bits - 5)) & 31]);
      bits -= 5;
    }
  }
  if (bits > 0) {
    out.write(_base32Alphabet[(buffer << (5 - bits)) & 31]);
  }
  return out.toString();
}

String generateRecoveryCode() => _base32Encode(randomBytes(20));

String formatRecoveryCode(String code) {
  final c = normalizeRecoveryCode(code);
  final groups = <String>[];
  for (var i = 0; i < c.length; i += 4) {
    groups.add(c.substring(i, i + 4 > c.length ? c.length : i + 4));
  }
  return groups.join('-');
}

String normalizeRecoveryCode(String input) {
  final out = StringBuffer();
  for (final ch in input.toUpperCase().split('')) {
    final fixed = _recoveryFixups[ch] ?? ch;
    if (_base32Alphabet.contains(fixed)) out.write(fixed);
  }
  return out.toString();
}

bool looksLikeRecoveryCode(String input) =>
    normalizeRecoveryCode(input).length == 32;

Future<Uint8List> recoverySalt(String email) async {
  final digest = await Sha256().hash(
    utf8Bytes('kagi-recovery|v1|${email.trim().toLowerCase()}'),
  );
  return Uint8List.fromList(digest.bytes);
}

class RecoveryKeys {
  const RecoveryKeys(this.authKey, this.wrapKey);

  final String authKey;

  final Uint8List wrapKey;
}

Future<RecoveryKeys> deriveRecoveryKeys(
  String email,
  String code, [
  int iterations = recoveryIterations,
]) async {
  final normalized = normalizeRecoveryCode(code);
  if (normalized.isEmpty) {
    throw const FormatException('回復キーが空です');
  }
  final salt = await recoverySalt(email);
  final prk = await _pbkdf2(utf8Bytes(normalized), salt, iterations);
  final authKey = await _hkdf(prk, salt, 'kagi-recovery-auth');
  final wrapKey = await _hkdf(prk, salt, 'kagi-recovery-wrap');
  return RecoveryKeys(toBase64(authKey), wrapKey);
}

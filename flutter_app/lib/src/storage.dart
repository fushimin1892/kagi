library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'crypto.dart' show Sealed;

const _keyServer = 'kagi.server';
const _keySession = 'kagi.session';
const _keyPin = 'kagi.pin';
const _keyBio = 'kagi.bio';

/// Face ID・指紋でロック解除するための記録。データの鍵（DEK）を、Face ID・指紋が通ったときだけ
/// 取り出せる秘密で包んだもの。秘密そのものは端末の外（サーバー）に出さない
class BioRecord {
  const BioRecord({
    required this.credentialId,
    required this.salt,
    required this.sealedSecret,
    required this.wrapped,
    required this.userId,
    required this.keyCheck,
  });

  /// ブラウザ版：パスキーの ID と、秘密を取り出すときに渡す値。Android 版は空
  final String credentialId;
  final String salt;

  /// Android 版：Keystore の鍵（指紋・顔認証が通ったときだけ使える）で暗号化した秘密。ブラウザ版は空
  final String sealedSecret;
  final Sealed wrapped;
  final String userId;
  final String keyCheck;

  factory BioRecord.fromJson(Map<String, dynamic> json) => BioRecord(
    credentialId: (json['credentialId'] as String?) ?? '',
    salt: (json['salt'] as String?) ?? '',
    sealedSecret: (json['sealedSecret'] as String?) ?? '',
    wrapped: Sealed.fromJson((json['wrapped'] as Map).cast<String, dynamic>()),
    userId: (json['userId'] as String?) ?? '',
    keyCheck: (json['keyCheck'] as String?) ?? '',
  );

  Map<String, dynamic> toJson() => {
    'credentialId': credentialId,
    'salt': salt,
    'sealedSecret': sealedSecret,
    'wrapped': wrapped.toJson(),
    'userId': userId,
    'keyCheck': keyCheck,
  };
}

class StoredSession {
  const StoredSession({
    required this.token,
    required this.email,
    required this.expiresAt,
  });

  final String token;
  final String email;
  final int expiresAt;

  factory StoredSession.fromJson(Map<String, dynamic> json) => StoredSession(
    token: json['token'] as String,
    email: (json['email'] as String?) ?? '',
    expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'token': token,
    'email': email,
    'expiresAt': expiresAt,
  };
}

class PinRecord {
  const PinRecord({
    required this.email,
    required this.salt,
    required this.iterations,
    required this.wrapped,
    required this.failures,
    this.userId = '',
    this.keyCheck = '',
    this.kdf = '',
    this.memoryKiB = 0,
  });

  final String email;
  final String salt;
  final int iterations;

  /// 鍵の作り方。'argon2id'（新しい形）か、空（以前の PBKDF2）
  final String kdf;
  final int memoryKiB;
  final Sealed wrapped;
  final int failures;

  // 同じメールアドレスで作り直したアカウントに、古い PIN を使わせないための印。
  // 以前の版で作った PIN には無い（空文字）
  final String userId;
  final String keyCheck;

  factory PinRecord.fromJson(Map<String, dynamic> json) => PinRecord(
    email: (json['email'] as String?) ?? '',
    salt: json['salt'] as String,
    iterations: (json['iterations'] as num).toInt(),
    wrapped: Sealed.fromJson((json['wrapped'] as Map).cast<String, dynamic>()),
    failures: (json['failures'] as num?)?.toInt() ?? 0,
    userId: (json['userId'] as String?) ?? '',
    keyCheck: (json['keyCheck'] as String?) ?? '',
    kdf: (json['kdf'] as String?) ?? '',
    memoryKiB: (json['m'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'email': email,
    'salt': salt,
    'iterations': iterations,
    'wrapped': wrapped.toJson(),
    'failures': failures,
    'userId': userId,
    'keyCheck': keyCheck,
    if (kdf.isNotEmpty) 'kdf': kdf,
    if (memoryKiB > 0) 'm': memoryKiB,
  };

  PinRecord copyWith({int? failures, String? userId, String? keyCheck}) =>
      PinRecord(
        email: email,
        salt: salt,
        iterations: iterations,
        wrapped: wrapped,
        failures: failures ?? this.failures,
        userId: userId ?? this.userId,
        keyCheck: keyCheck ?? this.keyCheck,
        kdf: kdf,
        memoryKiB: memoryKiB,
      );
}

class KagiStorage {
  KagiStorage._();

  static const _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );

  static Directory? _documents;
  static Directory? _cache;

  static Future<void> init() async {
    if (kIsWeb) return;
    try {
      _documents = await getApplicationDocumentsDirectory();
      _cache = await getTemporaryDirectory();
    } catch (_) {
      _documents = null;
      _cache = null;
    }
  }

  static Future<String?> _read(String key) async {
    try {
      return await _secure.read(key: key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(String key, String? value) async {
    try {
      if (value == null) {
        await _secure.delete(key: key);
      } else {
        await _secure.write(key: key, value: value);
      }
    } catch (_) {
      throw StateError('端末の安全な保存領域を更新できませんでした。端末の空き容量とロック設定を確認して再試行してください。');
    }
  }

  static Future<Map<String, dynamic>?> _readJson(String key) async {
    final raw = await _read(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> getServer() => _read(_keyServer);

  static Future<void> setServer(String? url) => _write(_keyServer, url);

  static Future<StoredSession?> getSession() async {
    final json = await _readJson(_keySession);
    if (json == null) return null;
    try {
      return StoredSession.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setSession(StoredSession? session) => _write(
    _keySession,
    session == null ? null : jsonEncode(session.toJson()),
  );

  static Future<PinRecord?> getPin() async {
    final json = await _readJson(_keyPin);
    if (json == null) return null;
    try {
      return PinRecord.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setPin(PinRecord? record) async {
    await _write(_keyPin, record == null ? null : jsonEncode(record.toJson()));
    // PIN を消すとき（ログアウト・消去・別のアカウント）は、Face ID・指紋の記録も一緒に消す
    if (record == null) await _write(_keyBio, null);
  }

  static Future<BioRecord?> getBio() async {
    final json = await _readJson(_keyBio);
    if (json == null) return null;
    try {
      return BioRecord.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setBio(BioRecord? record) =>
      _write(_keyBio, record == null ? null : jsonEncode(record.toJson()));

  static Future<int> bumpPinFailure() async {
    final record = await getPin();
    if (record == null) {
      throw StateError('PIN の試行回数を保存できませんでした。パスワードでログインし直してください。');
    }
    final next = record.copyWith(failures: record.failures + 1);
    await setPin(next);
    return next.failures;
  }

  static Future<void> resetPinFailures() async {
    final record = await getPin();
    if (record == null || record.failures == 0) return;
    await setPin(record.copyWith(failures: 0));
  }

  static Directory? _dir(Directory? base, String name) {
    if (base == null) return null;
    final dir = Directory('${base.path}${Platform.pathSeparator}$name');
    try {
      if (!dir.existsSync()) dir.createSync(recursive: true);
    } catch (_) {
      return null;
    }
    return dir;
  }

  static Directory? get _cacheDir => _dir(_documents, 'kagi');

  /// シークレットチャットの画像（暗号化したもの）の置き場所。端末の鍵を消すとき一緒に消える（kagi の中）
  static Directory? secretImageDirectory(String user) =>
      _dir(_cacheDir, 'secret-img${Platform.pathSeparator}$user');

  static Future<Map<String, dynamic>?> readCache(String name) async {
    final dir = _cacheDir;
    if (dir == null) return null;
    try {
      final file = File('${dir.path}${Platform.pathSeparator}$name.json');
      if (!file.existsSync()) return null;
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<void> writeCache(String name, Object value) async {
    final dir = _cacheDir;
    if (dir == null) return;
    try {
      final file = File('${dir.path}${Platform.pathSeparator}$name.json');
      await file.writeAsString(jsonEncode(value));
    } catch (_) {}
  }

  static void clearCache() {
    final dir = _cacheDir;
    if (dir == null) return;
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  static Directory? mediaDirectory() => _dir(_cache, 'kagi-media');

  static void clearMedia() {
    if (_cache == null) return;
    try {
      final dir = Directory(
        '${_cache!.path}${Platform.pathSeparator}kagi-media',
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  static Directory? cipherDirectory() => _dir(_cache, 'kagi-cipher');

  static void clearCipher() {
    if (_cache == null) return;
    try {
      final dir = Directory(
        '${_cache!.path}${Platform.pathSeparator}kagi-cipher',
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  static Future<void> wipeDevice() async {
    try {
      await Future.wait([setSession(null), setPin(null)]);
    } finally {
      clearCache();
      clearMedia();
      clearCipher();
    }
  }
}

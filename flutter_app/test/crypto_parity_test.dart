library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;

String toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List fromHex(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  late Map<String, dynamic> v;

  setUpAll(() {
    final file = File('test/vectors.json');
    if (!file.existsSync()) {
      fail('test/vectors.json がありません（暗号の照合用の固定データ）。');
    }
    v = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  });

  group('変換', () {
    test('base64 が一致する', () {
      for (final item in v['base64'] as List) {
        final bytes = fromHex(item['bytesHex'] as String);
        expect(
          c.toBase64(bytes),
          item['base64'],
          reason: 'bytes=${item['bytesHex']}',
        );
      }
    });

    test('base64 を元のバイト列に戻せる', () {
      for (final item in v['base64'] as List) {
        expect(toHex(c.fromBase64(item['base64'] as String)), item['bytesHex']);
      }
    });

    test('base64url が一致し、戻せる', () {
      final item = v['base64Url'] as Map<String, dynamic>;
      final bytes = fromHex(item['bytesHex'] as String);
      expect(c.toBase64Url(bytes), item['value']);
      expect(toHex(c.fromBase64(item['value'] as String)), item['bytesHex']);
    });

    test('UTF-8 が一致する', () {
      for (final item in v['utf8'] as List) {
        expect(
          toHex(c.utf8Bytes(item['text'] as String)),
          item['hex'],
          reason: 'text=${item['text']}',
        );
        expect(c.fromUtf8(fromHex(item['hex'] as String)), item['text']);
      }
    });
  });

  group('鍵の導出', () {
    test('emailSalt が一致する', () async {
      final item = v['emailSalt'] as Map<String, dynamic>;
      final salt = await c.emailSalt(item['email'] as String);
      expect(toHex(salt), item['hex']);
    });

    test('authKey と masterKey が一致する', () async {
      final item = v['accountKeys'] as Map<String, dynamic>;
      final keys = await c.deriveAccountKeys(
        item['email'] as String,
        item['password'] as String,
        c.KdfParams.pbkdf2(item['iterations'] as int),
      );
      expect(keys.authKey, item['authKey']);
      expect(toHex(keys.masterKey), item['masterKeyHex']);
    });

    test('共有リンクの鍵が一致する（NUL 区切り込み）', () async {
      final item = v['shareKey'] as Map<String, dynamic>;
      final key = await c.deriveShareKey(
        item['password'] as String,
        item['secret'] as String,
        fromHex(item['saltHex'] as String),
        item['iterations'] as int,
      );
      expect(toHex(key), item['hex']);
    });

    test('PIN の鍵が一致する', () async {
      final item = v['pinKey'] as Map<String, dynamic>;
      final key = await c.derivePinKey(
        item['pin'] as String,
        fromHex(item['saltHex'] as String),
        item['iterations'] as int,
      );
      expect(toHex(key), item['hex']);
    });
    test('回復キーの正規化が一致する', () {
      for (final item in v['recoveryNormalize'] as List) {
        expect(
          c.normalizeRecoveryCode(item['input'] as String),
          item['expect'],
          reason: 'input=${item['input']}',
        );
      }
    });

    test('回復キーの表示形が一致する', () {
      final item = v['recoveryFormat'] as Map<String, dynamic>;
      expect(
        c.normalizeRecoveryCode(item['input'] as String),
        item['normalized'],
      );
      expect(c.formatRecoveryCode(item['input'] as String), item['formatted']);
      expect(c.looksLikeRecoveryCode(item['input'] as String), isTrue);
      expect(c.looksLikeRecoveryCode('みじかい'), isFalse);
    });

    test('新しく作った回復キーは 32 文字になる', () {
      final code = c.generateRecoveryCode();
      expect(code.length, 32);
      expect(c.normalizeRecoveryCode(code), code);
      expect(c.looksLikeRecoveryCode(code), isTrue);
      expect(c.formatRecoveryCode(code).split('-').length, 8);
      expect(c.generateRecoveryCode(), isNot(code));
    });

    test('recoverySalt が一致する', () async {
      final item = v['recoverySalt'] as Map<String, dynamic>;
      expect(toHex(await c.recoverySalt(item['email'] as String)), item['hex']);
    });

    test('deriveRecoveryKeys が一致する', () async {
      final item = v['recoveryKeys'] as Map<String, dynamic>;
      final keys = await c.deriveRecoveryKeys(
        item['email'] as String,
        item['code'] as String,
        item['iterations'] as int,
      );
      expect(keys.authKey, item['authKey']);
      expect(toHex(keys.wrapKey), item['wrapKeyHex']);
    });

    test('区切りを打ち直しても同じ鍵になる', () async {
      final item = v['recoveryKeys'] as Map<String, dynamic>;
      final messy = (item['code'] as String).replaceAll('-', ' ').toLowerCase();
      final keys = await c.deriveRecoveryKeys(
        item['email'] as String,
        messy,
        item['iterations'] as int,
      );
      expect(keys.authKey, item['authKey']);
    });
  });

  group('AES-GCM', () {
    test('認証キーはデータ鍵の復号に使えない', () async {
      final keys = await c.deriveAccountKeys(
        'privacy@example.com',
        'test-only-password',
        const c.KdfParams.pbkdf2(1000),
      );
      final dek = c.randomBytes(32);
      final wrapped = await c.seal(keys.masterKey, dek);
      expect(
        () => c.open(c.fromBase64(keys.authKey), wrapped),
        throwsA(anything),
      );
      expect(await c.open(keys.masterKey, wrapped), dek);
    });

    test('回復認証キーは回復用ラップ鍵の代わりにならない', () async {
      final keys = await c.deriveRecoveryKeys(
        'privacy@example.com',
        c.generateRecoveryCode(),
        1000,
      );
      final dek = c.randomBytes(32);
      final wrapped = await c.seal(keys.wrapKey, dek);
      expect(
        () => c.open(c.fromBase64(keys.authKey), wrapped),
        throwsA(anything),
      );
      expect(await c.open(keys.wrapKey, wrapped), dek);
    });

    test('共有パスワードだけでは動画鍵を取り出せない', () async {
      final salt = c.randomBytes(16);
      final key = await c.deriveShareKey(
        'test-password',
        'fragment-secret',
        salt,
        1000,
      );
      final wrapped = await c.seal(key, c.randomBytes(32));
      final withoutFragment = await c.deriveShareKey(
        'test-password',
        '',
        salt,
        1000,
      );
      expect(() => c.open(withoutFragment, wrapped), throwsA(anything));
    });

    test('JS 側が封をしたものを開ける', () async {
      final item = v['aesGcm'] as Map<String, dynamic>;
      final plain = await c.open(
        fromHex(item['keyHex'] as String),
        c.Sealed(item['iv'] as String, item['ct'] as String),
      );
      expect(toHex(plain), item['plainHex']);
    });

    test('自分で封をして自分で開ける', () async {
      final key = c.randomBytes(32);
      final plain = c.utf8Bytes('往復の確認 🔐\n改行あり');
      final sealed = await c.seal(key, plain);
      expect(toHex(await c.open(key, sealed)), toHex(plain));
    });

    test('JSON の往復', () async {
      final key = c.randomBytes(32);
      final value = {'title': '通院', 'memo': '紹介状\n持参', 'at': 1790000000000};
      final sealed = await c.sealJson(key, value);
      expect(await c.openJson(key, sealed), value);
    });

    test('鍵が違うと開けない', () async {
      final key = c.randomBytes(32);
      final sealed = await c.seal(key, c.utf8Bytes('ひみつ'));
      expect(() => c.open(c.randomBytes(32), sealed), throwsA(anything));
    });

    test('1 バイト書き換えると失敗する（改ざん検知）', () async {
      final key = c.randomBytes(32);
      final sealed = await c.seal(key, c.utf8Bytes('ひみつ'));
      final raw = c.fromBase64(sealed.ct);
      raw[3] ^= 1;
      expect(
        () => c.open(key, c.Sealed(sealed.iv, c.toBase64(raw))),
        throwsA(anything),
      );
    });
  });

  group('動画チャンク', () {
    test('チャンク番号の桁あふれによる nonce 再利用を拒否する', () {
      final nonce = c.makeFileNonce();
      expect(() => c.chunkNonce(nonce, -1), throwsArgumentError);
      expect(() => c.chunkNonce(nonce, 0x100000000), throwsArgumentError);
      expect(() => c.chunkNonce(Uint8List(7), 0), throwsArgumentError);
      expect(c.chunkNonce(nonce, 0xffffffff).sublist(8), [255, 255, 255, 255]);
    });
    test('chunkNonce が一致する', () {
      final fileNonce = fromHex(
        (v['encryptChunk'] as Map<String, dynamic>)['fileNonceHex'] as String,
      );
      for (final item in v['chunkNonce'] as List) {
        expect(
          toHex(c.chunkNonce(fileNonce, item['index'] as int)),
          item['hex'],
          reason: 'index=${item['index']}',
        );
      }
    });

    test('encryptChunk が同じ暗号文を出す', () async {
      final item = v['encryptChunk'] as Map<String, dynamic>;
      final fileKey = fromHex(item['fileKeyHex'] as String);
      final fileNonce = fromHex(item['fileNonceHex'] as String);
      final plain = fromHex(item['plainHex'] as String);
      for (final chunk in item['chunks'] as List) {
        final cipher = await c.encryptChunk(
          fileKey,
          fileNonce,
          chunk['index'] as int,
          plain,
        );
        expect(
          toHex(cipher),
          chunk['cipherHex'],
          reason: 'index=${chunk['index']}',
        );
      }
    });

    test('decryptChunk で元に戻る', () async {
      final item = v['encryptChunk'] as Map<String, dynamic>;
      final fileKey = fromHex(item['fileKeyHex'] as String);
      final fileNonce = fromHex(item['fileNonceHex'] as String);
      for (final chunk in item['chunks'] as List) {
        final plain = await c.decryptChunk(
          fileKey,
          fileNonce,
          chunk['index'] as int,
          fromHex(chunk['cipherHex'] as String),
        );
        expect(toHex(plain), item['plainHex']);
      }
    });

    test('チャンクの順番を入れ替えると失敗する', () async {
      final item = v['encryptChunk'] as Map<String, dynamic>;
      final fileKey = fromHex(item['fileKeyHex'] as String);
      final fileNonce = fromHex(item['fileNonceHex'] as String);
      final first = (item['chunks'] as List).first;
      expect(
        () => c.decryptChunk(
          fileKey,
          fileNonce,
          1,
          fromHex(first['cipherHex'] as String),
        ),
        throwsA(anything),
      );
    });

    test('encryptedSize が一致する', () {
      for (final item in v['encryptedSize'] as List) {
        expect(
          c.encryptedSize(item['totalSize'] as int, item['chunkSize'] as int),
          item['expect'],
          reason: 'total=${item['totalSize']}',
        );
      }
    });

    test('chunkRange が一致する', () {
      for (final item in v['chunkRange'] as List) {
        final r = c.chunkRange(
          item['index'] as int,
          item['chunkSize'] as int,
          item['totalSize'] as int,
        );
        expect(r.start, item['start'], reason: 'index=${item['index']}');
        expect(r.length, item['length']);
        expect(r.plainLength, item['plainLen']);
        expect(r.chunks, item['chunks']);
      }
    });
  });
}

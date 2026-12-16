library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/api.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/media.dart';
import 'package:kagi/src/sanitized_video.dart';
import 'package:kagi/src/storage.dart';
import 'package:kagi/src/vault.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.root);

  final Directory root;

  Directory _sub(String name) {
    final dir = Directory('${root.path}${Platform.pathSeparator}$name');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  @override
  Future<String?> getApplicationDocumentsPath() async => _sub('documents').path;

  @override
  Future<String?> getTemporaryPath() async => _sub('cache').path;

  @override
  Future<String?> getApplicationSupportPath() async => _sub('support').path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides.global = null;

  var serverUrl = (Platform.environment['KAGI_SERVER'] ?? '').replaceAll(
    RegExp(r'/+$'),
    '',
  );
  Process? testServer;

  late Directory root;
  late Uint8List dek;
  late String email;
  late String password;
  late c.AccountKeys keys;

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('kagi-media-test-');
    PathProviderPlatform.instance = _FakePathProvider(root);
    await KagiStorage.init();
    // メタデータ除去は Android / ブラウザ専用なので、ここでは元のファイルをそのまま使う
    // （除去そのものは mp4_metadata_test.dart で確かめる）
    Media.sanitizerForTest = (p) async => SanitizedVideo(
      path: p.path,
      name: p.name,
      size: p.size,
      mimeType: p.mimeType,
      durationMs: p.durationMs,
    );

    if (serverUrl.isEmpty) {
      testServer = await _startTestServer();
      serverUrl = await _readServerUrl(testServer!);
    }
    api.baseUrl = serverUrl;

    try {
      await api.health(serverUrl);
    } catch (_) {
      fail(
        'Kagi サーバーに繋がりません（$serverUrl）。'
        'server フォルダで node index.js を実行してから、もう一度お試しください。',
      );
    }

    email = 'darttest${DateTime.now().millisecondsSinceEpoch}@example.com';
    password = 'Dart-Media-77!';

    // アプリの新規登録と同じく、今のやり方（Argon2id）で鍵を作る。
    // 登録の無いアドレスへの /api/auth/params の返事は、登録の有無を隠すため前のやり方のこともある
    const kdf = c.KdfParams.current;
    keys = await c.deriveAccountKeys(email, password, kdf);
    dek = c.randomBytes(32);

    final reg = await api.post('/api/auth/register', {
      'email': email,
      'authKey': keys.authKey,
      'wrappedDek': (await c.seal(keys.masterKey, dek)).toJson(),
      'kdf': kdf.toJson(),
    }, auth: false);

    final link = reg['devVerifyLink'] as String?;
    expect(link, isNotNull, reason: 'サーバーが開発モードではないようです');
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse(link!));
    await (await request.close()).drain<void>();
    client.close();

    final login = await api.post('/api/auth/login', {
      'email': email,
      'authKey': keys.authKey,
      'remember': true,
    }, auth: false);
    api.token = login['token'] as String;

    final unlocked = await c.open(
      keys.masterKey,
      c.Sealed.fromJson((login['wrappedDek'] as Map).cast<String, dynamic>()),
    );
    expect(c.bytesEqual(unlocked, dek), isTrue, reason: 'サーバーから戻った鍵を開けませんでした');
  });

  tearDownAll(() async {
    try {
      await api.post('/api/auth/delete-account', {'authKey': keys.authKey});
    } catch (_) {}
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
    await testServer?.stdin.close();
  });

  PickedVideo makeVideo(String name) {
    final size = c.defaultChunkSize * 3 + 517119;
    final bytes = Uint8List(size);
    for (var offset = 0; offset < size; offset += 65536) {
      final chunk = c.randomBytes(
        offset + 65536 > size ? size - offset : 65536,
      );
      bytes.setRange(offset, offset + chunk.length, chunk);
    }
    final file = File('${root.path}${Platform.pathSeparator}$name');
    file.writeAsBytesSync(bytes);
    return PickedVideo(
      path: file.path,
      name: name,
      size: size,
      mimeType: 'video/mp4',
      durationMs: 184000,
    );
  }

  // 大きな動画は、大きさをそろえる詰め物が 1 チャンクより大きく、チャンクが丸ごと詰め物になる。
  // iPhone で 907MB・410MB の動画が送れなかった不具合の確かめ（時間がかかるので KAGI_BIG_TEST=1 のときだけ）
  test(
    '詰め物が何チャンクにもなる大きな動画（132MB）も送れて、元どおりに戻せる',
    () async {
      final size = 132 * 1024 * 1024 + 1;
      final file = File('${root.path}${Platform.pathSeparator}big.mp4');
      final raf = file.openSync(mode: FileMode.write);
      // MP4 として扱われるよう、先頭を ftyp ボックスにする（ここから詰め物が付く）
      raf.writeFromSync([
        0,
        0,
        0,
        24,
        0x66,
        0x74,
        0x79,
        0x70,
        0x69,
        0x73,
        0x6f,
        0x6d,
      ]);
      final block = c.randomBytes(1024 * 1024);
      var written = 12;
      while (written < size) {
        final n = size - written < block.length ? size - written : block.length;
        raf.writeFromSync(block, 0, n);
        written += n;
      }
      raf.closeSync();
      final picked = PickedVideo(
        path: file.path,
        name: 'big.mp4',
        size: size,
        mimeType: 'video/mp4',
        durationMs: 1000,
      );
      final up = await Media.uploadVideo(dek: dek, picked: picked);
      expect(
        up.totalSize,
        c.paddedLength(size + 16, minimum: 0),
        reason: '送った大きさは、詰め物で段にそろえた大きさ',
      );
      expect(
        up.totalSize - size,
        greaterThan(2 * c.defaultChunkSize),
        reason: '詰め物が 2 チャンク以上ある大きさで試す',
      );
      final list = await Media.listVideos(dek);
      final video = list.items.firstWhere((v) => v.id == up.id);
      final path = await Media.prepareForPlayback(video: video, dek: dek);
      final back = File(path);
      expect(back.lengthSync(), greaterThanOrEqualTo(size));
      final a = file.openSync();
      final b = back.openSync();
      try {
        for (var at = 0; at < size; at += 8 * 1024 * 1024) {
          final n = size - at < 8 * 1024 * 1024 ? size - at : 8 * 1024 * 1024;
          a.setPositionSync(at);
          b.setPositionSync(at);
          expect(
            c.bytesEqual(a.readSync(n), b.readSync(n)),
            isTrue,
            reason: '$at から',
          );
        }
      } finally {
        a.closeSync();
        b.closeSync();
      }
      await Media.removeVideo(video);
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: Platform.environment['KAGI_BIG_TEST'] == '1'
        ? false
        : 'KAGI_BIG_TEST=1 のときだけ（大きな動画を送るため）',
  );

  group('動画', () {
    late PickedVideo source;
    late Uint8List original;
    late StoredVideo uploaded;

    test('暗号化してアップロードできる', () async {
      source = makeVideo('家族旅行 2026.mp4');
      original = File(source.path).readAsBytesSync();

      final progress = <MediaProgress>[];
      uploaded = await Media.uploadVideo(
        dek: dek,
        picked: source,
        onProgress: progress.add,
      );

      expect(uploaded.id, isNotEmpty);
      expect(uploaded.totalSize, original.length);
      expect(
        progress.length,
        (original.length / c.defaultChunkSize).ceil(),
        reason: '進捗がチャンクごとに届いていません',
      );
      expect(progress.last.ratio, 1.0);
      expect(
        uploaded.encryptedSize,
        c.encryptedSize(original.length, c.defaultChunkSize),
        reason: '暗号文のサイズが計算と合いません',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('一覧に出て、ファイル名を復号できる', () async {
      final list = await Media.listVideos(dek);
      expect(list.offline, isFalse);
      expect(list.items, hasLength(1));
      expect(list.items.first.name, source.name);
      expect(list.items.first.durationMs, 184000);
      expect(list.items.first.readable, isTrue);
    });

    test('サーバーの応答にファイル名の平文が無い', () async {
      final client = HttpClient();
      final request = await client.getUrl(Uri.parse('$serverUrl/api/videos'));
      request.headers.set('authorization', 'Bearer ${api.token}');
      final response = await request.close();
      final body = await response
          .transform(const SystemEncoding().decoder)
          .join();
      client.close();
      expect(body.contains('家族旅行'), isFalse, reason: 'ファイル名がそのまま送られています');
    });

    test('落として復号すると、元のバイト列と完全に一致する', () async {
      final list = await Media.listVideos(dek);
      final video = list.items.first;

      final phases = <String>{};
      final path = await Media.prepareForPlayback(
        video: video,
        dek: dek,
        onProgress: (p) => phases.add(p.phase),
      );

      expect(phases, containsAll(<String>['download', 'decrypt']));

      final restored = File(path);
      expect(restored.existsSync(), isTrue);
      expect(restored.lengthSync(), original.length);

      final bytes = restored.readAsBytesSync();
      var same = bytes.length == original.length;
      if (same) {
        for (var i = 0; i < bytes.length; i++) {
          if (bytes[i] != original[i]) {
            same = false;
            break;
          }
        }
      }
      expect(same, isTrue, reason: '復号した動画が元と違います');

      final dir = KagiStorage.mediaDirectory()!;
      final leftover = File(
        '${dir.path}${Platform.pathSeparator}${video.id}.enc',
      );
      expect(leftover.existsSync(), isFalse, reason: '一時ファイルが残っています');
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('2 回目は作り直さずに同じファイルを返す', () async {
      final list = await Media.listVideos(dek);
      final video = list.items.first;
      final first = await Media.prepareForPlayback(video: video, dek: dek);

      final phases = <String>[];
      final second = await Media.prepareForPlayback(
        video: video,
        dek: dek,
        onProgress: (p) => phases.add(p.phase),
      );

      expect(second, first);
      expect(phases, isEmpty, reason: '2 回目に通信が発生しています');
    });
  });

  group('大きさを隠す詰め物', () {
    test('MP4 は free ボックスで段にそろえて送り、元の動画はそのまま読める', () async {
      // ftyp で始まる MP4 らしいファイル（チャンクの境目をまたぐ大きさ）
      final realSize = c.defaultChunkSize * 2 + 300001;
      final bytes = c.randomBytes(realSize);
      bytes.setRange(0, 8, const [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70]);
      final file = File('${root.path}${Platform.pathSeparator}pad.mp4');
      file.writeAsBytesSync(bytes);

      final stored = await Media.uploadVideo(
        dek: dek,
        picked: PickedVideo(
          path: file.path,
          name: 'pad.mp4',
          size: realSize,
          mimeType: 'video/mp4',
        ),
      );
      final padded = c.paddedLength(realSize + 16, minimum: 0);
      expect(stored.totalSize, padded, reason: 'サーバーに元の大きさが見えています');
      expect(stored.shownSize, realSize);

      final listed = (await Media.listVideos(dek)).items
          .firstWhere((v) => v.id == stored.id);
      expect(listed.totalSize, padded);
      expect(listed.shownSize, realSize, reason: '画面には元の大きさを出す');

      final path = await Media.prepareForPlayback(video: listed, dek: dek);
      final out = File(path).readAsBytesSync();
      expect(out.length, padded);
      expect(out.sublist(0, realSize), bytes, reason: '元の部分が変わっています');
      final pad = padded - realSize;
      final box = ByteData.sublistView(out, realSize, realSize + 8);
      expect(box.getUint32(0), pad, reason: 'free ボックスの大きさが違います');
      expect(
        String.fromCharCodes(out.sublist(realSize + 4, realSize + 8)),
        'free',
      );
      expect(out.sublist(realSize + 8).every((b) => b == 0), isTrue);

      await Media.removeVideo(listed);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });

  group('共有リンク', () {
    const sharePassword = 'himitsu-dart-2026';
    late ShareLink share;
    late StoredVideo video;

    test('発行できる', () async {
      video = (await Media.listVideos(dek)).items.first;
      share = await Media.createShare(
        dek: dek,
        video: video,
        password: sharePassword,
        expiresInHours: 24,
        maxViews: 5,
        label: 'テスト',
      );
      expect(share.url, contains('#'));
      expect(share.url!.split('#')[1].length, greaterThanOrEqualTo(20));
    });

    test('受け取った人が復号できる（パスワード + URL の # 以降）', () async {
      final secret = share.url!.split('#')[1];
      final meta = await api.get('/api/s/${share.token}');

      final kdf = (meta['kdf'] as Map).cast<String, dynamic>();
      final viewerKey = await c.deriveShareKey(
        sharePassword,
        secret,
        c.fromBase64(kdf['salt'] as String),
        (kdf['iterations'] as num).toInt(),
      );

      final fileKey = await c.open(
        viewerKey,
        c.Sealed.fromJson((meta['wrappedKey'] as Map).cast<String, dynamic>()),
      );
      final nameInfo = await c.openJson(
        viewerKey,
        c.Sealed.fromJson((meta['nameCt'] as Map).cast<String, dynamic>()),
      );
      expect(nameInfo['name'], video.name);

      final chunkSize = (meta['chunkSize'] as num).toInt();
      final totalSize = (meta['totalSize'] as num).toInt();
      final range = c.chunkRange(0, chunkSize, totalSize);

      final hit = await api.post('/api/s/${share.token}/hit', {}, auth: false);
      final ticket = Uri.encodeQueryComponent(hit['ticket'] as String);

      final client = HttpClient();
      final request = await client.getUrl(
        Uri.parse('$serverUrl/api/s/${share.token}/data?t=$ticket'),
      );
      request.headers.set(
        'Range',
        'bytes=${range.start}-${range.start + range.length - 1}',
      );
      final response = await request.close();
      final builder = BytesBuilder();
      await for (final part in response) {
        builder.add(part);
      }
      client.close();

      final plain = await c.decryptChunk(
        fileKey,
        c.fromBase64(meta['nonce'] as String),
        0,
        builder.toBytes(),
      );
      expect(plain.length, range.plainLength);
    });

    test('パスワードが違うと開けない', () async {
      final secret = share.url!.split('#')[1];
      final meta = await api.get('/api/s/${share.token}');
      final kdf = (meta['kdf'] as Map).cast<String, dynamic>();
      final wrong = await c.deriveShareKey(
        'ちがう',
        secret,
        c.fromBase64(kdf['salt'] as String),
        (kdf['iterations'] as num).toInt(),
      );
      expect(
        () => c.open(
          wrong,
          c.Sealed.fromJson(
            (meta['wrappedKey'] as Map).cast<String, dynamic>(),
          ),
        ),
        throwsA(anything),
      );
    });

    test('URL の # 以降が違うと開けない', () async {
      final meta = await api.get('/api/s/${share.token}');
      final kdf = (meta['kdf'] as Map).cast<String, dynamic>();
      final wrong = await c.deriveShareKey(
        sharePassword,
        c.toBase64Url(c.randomBytes(16)),
        c.fromBase64(kdf['salt'] as String),
        (kdf['iterations'] as num).toInt(),
      );
      expect(
        () => c.open(
          wrong,
          c.Sealed.fromJson(
            (meta['wrappedKey'] as Map).cast<String, dynamic>(),
          ),
        ),
        throwsA(anything),
      );
    });

    test('一覧に出て、# 以降を含む URL を取り出せる', () async {
      final list = await Media.listShares(dek);
      expect(list, hasLength(1));
      expect(list.first.url, share.url);
      expect(list.first.maxViews, 5);
    });

    test('端末の控えが無くても（ブラウザ版・別の端末）、リンクを出し直せる', () async {
      await KagiStorage.writeCache('share-secrets', <String, dynamic>{});
      final list = await Media.listShares(dek);
      expect(list.first.url, share.url);
    });

    test('削除すると開けなくなる', () async {
      await Media.revokeShare(dek, share.token);
      try {
        await api.get('/api/s/${share.token}');
        fail('削除したリンクが開けてしまいました');
      } on ApiException catch (err) {
        expect(err.status, 404);
      }
      expect(await Media.listShares(dek), isEmpty);
    });
  });

  group('メモと予定', () {
    test('保存して読み出せる', () async {
      final note = await Vault.saveNote(
        dek,
        Note(title: '買い物', body: '牛乳\n卵', color: 2, pinned: true),
      );
      expect(note.id, isNotEmpty);

      final event = await Vault.saveEvent(
        dek,
        Event(
          title: '歯医者',
          date: '2026-10-05',
          allDay: false,
          startMin: 600,
          endMin: 660,
          memo: '保険証',
          color: 1,
        ),
      );
      expect(event.id, isNotEmpty);

      final all = await Vault.loadAll(dek);
      expect(all.notes, hasLength(1));
      expect(all.events, hasLength(1));
      expect(all.notes.first.body, '牛乳\n卵', reason: '改行が失われています');
      expect(all.events.first.startMin, 600);
      expect(all.broken, 0);

      final grouped = Vault.groupByDate(all.events);
      expect(grouped['2026-10-05'], hasLength(1));

      await Vault.remove(note.id);
      expect((await Vault.loadAll(dek)).notes, isEmpty);
    });
  });

  group('圏外', () {
    test('キャッシュから読める', () async {
      final good = api.baseUrl;
      api.baseUrl = 'http://127.0.0.1:1';
      try {
        final records = await Vault.loadAll(dek);
        expect(records.offline, isTrue);
        expect(records.events, hasLength(1), reason: 'キャッシュから予定を読めていません');

        final videos = await Media.listVideos(dek);
        expect(videos.offline, isTrue);
        expect(videos.items, hasLength(1));
      } finally {
        api.baseUrl = good;
      }
    });
  });

  group('後始末', () {
    test('動画を削除すると端末の複製も消える', () async {
      final video = (await Media.listVideos(dek)).items.first;
      final path = await Media.prepareForPlayback(video: video, dek: dek);
      expect(File(path).existsSync(), isTrue);

      await Media.removeVideo(video);
      expect((await Media.listVideos(dek)).items, isEmpty);
      expect(File(path).existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}

Future<Process> _startTestServer() {
  final dir =
      Platform.environment['KAGI_SERVER_DIR'] ??
      '${Platform.environment['USERPROFILE'] ?? ''}\\ai\\secure-app\\server';
  final script =
      '$dir${Platform.pathSeparator}tools${Platform.pathSeparator}test-server.js';
  if (!File(script).existsSync()) {
    fail(
      '検証用サーバーの起動スクリプトが見つかりません（$script）。'
      'KAGI_SERVER_DIR にサーバーのフォルダを指定してください。',
    );
  }
  return Process.start('node', [script, '--serve'], workingDirectory: dir);
}

Future<String> _readServerUrl(Process process) async {
  final errors = StringBuffer();
  process.stderr.transform(const SystemEncoding().decoder).listen(errors.write);
  final lines = process.stdout
      .transform(const SystemEncoding().decoder)
      .transform(const LineSplitter());
  await for (final line in lines) {
    if (line.startsWith('KAGI_TEST_SERVER ')) {
      return line.substring('KAGI_TEST_SERVER '.length).trim();
    }
  }
  fail('検証用サーバーが起動しませんでした\n$errors');
}

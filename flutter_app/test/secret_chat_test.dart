library;

// シークレットチャットを、検証用サーバーの中継を通して二人分の端末で確かめる。
// 文字・URL・画像（分けて送って組み立て直す）・送信の取り消し

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kagi/src/api.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/local_prefs.dart';
import 'package:kagi/src/secret_chat.dart';
import 'package:kagi/src/secret_image.dart';
import 'package:kagi/src/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.root);

  final Directory root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root.path;

  @override
  Future<String?> getTemporaryPath() async => root.path;

  @override
  Future<String?> getApplicationSupportPath() async => root.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  FlutterSecureStorage.setMockInitialValues({});

  Process? testServer;
  late c.AccountKeys keys;

  setUpAll(() async {
    PathProviderPlatform.instance = _FakePathProvider(
      Directory.systemTemp.createTempSync('kagi-secret-test-'),
    );
    await KagiStorage.init();
    testServer = await _startTestServer();
    api.baseUrl = await _readServerUrl(testServer!);
    final email = 'secret${DateTime.now().millisecondsSinceEpoch}@example.com';
    // アプリの新規登録と同じく、今のやり方（Argon2id）で鍵を作る。
    // 登録の無いアドレスへの /api/auth/params の返事は、登録の有無を隠すため前のやり方のこともある
    const kdf = c.KdfParams.current;
    keys = await c.deriveAccountKeys(email, 'Secret-Chat-Test-77!', kdf);
    final reg = await api.post('/api/auth/register', {
      'email': email,
      'authKey': keys.authKey,
      'wrappedDek': (await c.seal(keys.masterKey, c.randomBytes(32))).toJson(),
      'kdf': kdf.toJson(),
    }, auth: false);
    final client = HttpClient();
    final request = await client.getUrl(
      Uri.parse(reg['devVerifyLink'] as String),
    );
    await (await request.close()).drain<void>();
    client.close();
    final login = await api.post('/api/auth/login', {
      'email': email,
      'authKey': keys.authKey,
    }, auth: false);
    api.token = login['token'] as String;
  });

  tearDownAll(() async {
    await testServer?.stdin.close();
  });

  test('画像は小さくして、撮影場所などの情報（EXIF）を消した JPEG にする', () async {
    final photo = img.Image(width: 3000, height: 2000);
    img.fill(photo, color: img.ColorRgb8(200, 120, 40));
    photo.exif.gpsIfd['GPSLatitude'] = img.IfdValueRational(35, 1);
    photo.exif.imageIfd['Model'] = img.IfdValueAscii('Test Phone');
    final original = img.encodeJpg(photo, quality: 90);
    expect(img.decodeJpgExif(original)?.isEmpty, isFalse);

    final out = await prepareSecretImage(original);
    final back = img.decodeJpg(out)!;
    expect(back.width, 1280);
    expect(back.height, 853);
    expect(img.decodeJpgExif(out)?.isEmpty ?? true, isTrue);
    expect(out.length, lessThanOrEqualTo(maxSecretImageBytes));
  });

  test('文字・URL・画像を送れて、送信を取り消すと相手の端末からも消える', () async {
    final a = SecretVault.forTest();
    final b = SecretVault.forTest();
    await a.open('user-a', c.randomBytes(32));
    await b.open('user-b', c.randomBytes(32));

    final invite = await a.createInvite('あい');
    final chatB = await b.join(invite.code, 'びー');
    await a.sync();
    expect(a.chats, hasLength(1));
    final chatA = a.chats.single;
    expect(chatA.check, chatB.check);
    // 新しく始めた会話は、最初から鍵の順送り。最初に決めた鍵は端末に残さない
    expect(chatA.peerV2 && chatB.peerV2, isTrue);
    expect([
      chatA.sendKey,
      chatA.recvKey,
      chatB.sendKey,
      chatB.recvKey,
    ], everyElement(isNull));

    await a.send(chatA, '見て https://example.com/page');
    await b.sync();
    final textMsg = chatB.messages.last;
    expect(textMsg.text, '見て https://example.com/page');

    // 画像（いくつかに分けて届く大きさ）
    final noisy = img.Image(width: 900, height: 900);
    for (var y = 0; y < 900; y++) {
      for (var x = 0; x < 900; x++) {
        noisy.setPixelRgb(
          x,
          y,
          (x * 7 + y * 13) % 256,
          (x * y) % 256,
          (x ^ y) % 256,
        );
      }
    }
    final jpeg = await prepareSecretImage(img.encodeJpg(noisy, quality: 95));
    expect(jpeg.length, greaterThan(60 * 1024), reason: '分けて送る大きさで試す');
    // 中継から見ると、小さな画像も大きな画像も、同じ回数・同じ大きさの欠片に見える
    Future<List<int>> relayShapes() async {
      final items =
          (await api.post('/api/relay/boxes/${chatB.myBox}/fetch', {
                'key': chatB.myBoxKey,
              }, auth: false))['items']
              as List;
      return [for (final x in items) ((x as Map)['ct'] as String).length];
    }

    final tiny = await prepareSecretImage(
      img.encodeJpg(img.Image(width: 8, height: 8), quality: 50),
    );
    expect(tiny.length, lessThan(2 * 1024));
    await a.sendImage(chatA, tiny);
    final tinyShapes = await relayShapes();
    // 受け取りは、通信が一時的に失敗すると次の回にやり直す作り。
    // パソコンが重くても確かめられるよう、中継から消えるまで（最大 5 回）受け取る
    for (var i = 0; i < 5; i++) {
      await b.sync();
      if ((await relayShapes()).isEmpty) break;
    }
    await a.sendImage(chatA, jpeg);
    final bigShapes = await relayShapes();
    expect(tinyShapes, hasLength(20), reason: '小さな画像も 20 回に分けて送る');
    expect(bigShapes, hasLength(20), reason: '大きな画像も 20 回');
    expect(
      {...tinyShapes, ...bigShapes},
      hasLength(1),
      reason: 'どの欠片も同じ大きさ（中身の大きさが分からない）',
    );
    await b.sync();
    final imageMsg = chatB.messages.last;
    expect(imageMsg.hasImage, isTrue);
    expect(imageMsg.img, isNull, reason: '画像は会話の記録の中ではなく、別の置き場所に置く');
    final got = await b.imageOf(imageMsg);
    expect(got, isNotNull);
    expect(c.bytesEqual(got!, jpeg), isTrue, reason: '元の画像と同じに組み立て直せる');
    expect(chatB.parts, isEmpty);

    // 送信の取り消し（画像と文字）
    for (final sentImage in [
      ...chatA.messages.where((m) => m.mine && m.hasImage),
    ]) {
      await a.unsend(chatA, sentImage);
    }
    await a.unsend(
      chatA,
      chatA.messages.firstWhere((m) => m.mine && m.text.startsWith('見て')),
    );
    await b.sync();
    expect(
      chatB.messages.any((m) => m.hasImage),
      isFalse,
      reason: '相手の端末から画像が消える',
    );
    expect(
      chatB.messages.any((m) => m.text.startsWith('見て')),
      isFalse,
      reason: '相手の端末から文字も消える',
    );
    expect(
      chatB.messages.where((m) => m.system && m.text == '相手がメッセージの送信を取り消しました'),
      hasLength(3),
    );
    expect(
      chatA.messages.any((m) => m.hasImage || m.text.startsWith('見て')),
      isFalse,
    );

    // 相手のメッセージは取り消せない（取り消しの知らせを偽っても、自分の送ったものは消えない）
    await b.send(chatB, 'こんにちは');
    await a.sync();
    final fromB = chatA.messages.last;
    expect(fromB.mine, isFalse);
    await a.unsend(chatA, fromB);
    expect(chatA.messages.last.text, 'こんにちは');
  });

  test('鍵の順送り: 以前の形の会話も切り替わり、届かなかった分があっても続き、過去の暗号文は開けなくなる', () async {
    final a = SecretVault.forTest();
    final b = SecretVault.forTest();
    await a.open('old-a', c.randomBytes(32));
    await b.open('old-b', c.randomBytes(32));
    // 以前の形の会話（最初に決めた鍵だけ。鍵の順送りの情報は無い）を二人分つくる
    String rid() => c.toBase64Url(c.randomBytes(16));
    final boxA = rid(), boxB = rid(), keyA = rid(), keyB = rid();
    await api.post('/api/relay/boxes', {'id': boxA, 'key': keyA}, auth: false);
    await api.post('/api/relay/boxes', {'id': boxB, 'key': keyB}, auth: false);
    final k1 = c.toBase64(c.randomBytes(32));
    final k2 = c.toBase64(c.randomBytes(32));
    final chatA = SecretChat.fromJson({
      'id': 'ca',
      'pn': 'B',
      'mn': 'A',
      'mb': boxA,
      'mk': keyA,
      'pb': boxB,
      'sk': k1,
      'rk': k2,
      'ck': 'x',
      'at': 1,
    });
    final chatB = SecretChat.fromJson({
      'id': 'cb',
      'pn': 'A',
      'mn': 'B',
      'mb': boxB,
      'mk': keyB,
      'pb': boxA,
      'sk': k2,
      'rk': k1,
      'ck': 'x',
      'at': 1,
    });
    a.chats.add(chatA);
    b.chats.add(chatB);

    // 古いアプリの相手（知らせ無し・最初の鍵）から届いても読める
    final legacy = await c.sealJson(
      c.fromBase64(k1),
      {'k': 'msg', 'id': rid(), 't': '古いアプリから', 'at': 1, 'tm': 0},
      limit: 46 * 1024,
      minimum: 4096,
    );
    await api.post('/api/relay/boxes/$boxB/send', legacy.toJson(), auth: false);
    await b.sync();
    expect(chatB.messages.last.text, '古いアプリから');
    expect(chatB.peerV2, isFalse, reason: '相手が対応していなければ、以前の形のまま');

    // 新しいアプリどうしになると、知らせを交わして切り替わる
    await b.send(chatB, 'B から（以前の形・対応の知らせつき）');
    await a.sync();
    expect(chatA.messages.last.text, 'B から（以前の形・対応の知らせつき）');
    expect(chatA.peerV2, isTrue);
    await a.send(chatA, 'A から（鍵の順送り）');
    await b.sync();
    expect(chatB.messages.last.text, 'A から（鍵の順送り）');
    expect(chatB.peerV2, isTrue);
    await b.send(chatB, 'B から（鍵の順送り）');
    await a.sync();
    expect(chatA.messages.last.text, 'B から（鍵の順送り）');
    expect(
      [chatA.sendKey, chatA.recvKey, chatB.sendKey, chatB.recvKey],
      everyElement(isNull),
      reason: '切り替わったら、最初の鍵は両方の端末から消える',
    );

    // 1 通が届かなくても（別の受け箱へ行った）、次からは読める
    final realBox = chatA.peerBox;
    final lostBox = rid();
    await api.post('/api/relay/boxes', {
      'id': lostBox,
      'key': rid(),
    }, auth: false);
    final aJson = chatA.toJson()..['pb'] = lostBox;
    final detour = SecretChat.fromJson(aJson);
    a.chats
      ..remove(chatA)
      ..add(detour);
    await a.send(detour, '届かない 1 通');
    final back = SecretChat.fromJson(detour.toJson()..['pb'] = realBox);
    a.chats
      ..remove(detour)
      ..add(back);
    await a.send(back, '次の 1 通');
    await b.sync();
    expect(chatB.messages.last.text, '次の 1 通');
    expect(chatB.messages.any((m) => m.text == '届かない 1 通'), isFalse);
    expect(chatB.skipped, hasLength(1), reason: '飛ばした 1 通の鍵だけ取っておく');

    // 中継を通った暗号文を盗み見て取っておき、後で端末の鍵（いまの元）を盗んでも開けない
    await a.send(back, '盗み見される 1 通');
    final captured =
        (await api.post('/api/relay/boxes/${chatB.myBox}/fetch', {
              'key': chatB.myBoxKey,
            }, auth: false))['items']
            as List;
    expect(captured, hasLength(1));
    await b.sync();
    expect(chatB.messages.last.text, '盗み見される 1 通');
    final sealed = c.Sealed(
      (captured.single as Map)['iv'] as String,
      (captured.single as Map)['ct'] as String,
    );
    final stolen = <List<int>>[
      c.fromBase64(chatB.recvChain!),
      for (final v in chatB.skipped.values) c.fromBase64(v),
    ];
    Future<List<int>> hkdf(List<int> ikm, String info) async =>
        (await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
          secretKey: SecretKey(ikm),
          nonce: utf8.encode('kagi-ratchet'),
          info: utf8.encode(info),
        )).extractBytes();
    var opened = false;
    for (final k in stolen) {
      for (final key in [k, await hkdf(k, 'kagi-secret|msg')]) {
        try {
          await c.openJson(key, sealed);
          opened = true;
        } catch (_) {}
      }
    }
    expect(opened, isFalse, reason: '使い終わった鍵はもう端末に無い');
  });

  test('10 時間シークレットチャットを使わなければ、開かなくても全部消え、相手には会話の終わりが届く', () async {
    final dekA = c.randomBytes(32);
    final a = SecretVault.forTest();
    final b = SecretVault.forTest();
    await a.open('idle-a', dekA);
    await b.open('idle-b', c.randomBytes(32));
    final invite = await a.createInvite('A');
    final chatB = await b.join(invite.code, 'B');
    await a.sync();
    await a.send(a.chats.single, 'まだ使っている');
    await b.sync();

    // 最後に使った時刻を、何時間か前にずらす（端末の記録はデータの鍵で暗号化されている）
    const key = 'kagi.memo.cache.idle-a';
    Future<void> lastUsedHoursAgo(int hours) async {
      final raw = (await readLocalPref(key))!;
      final j = await c.openJson(
        dekA,
        c.Sealed.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>()),
      );
      expect(j['la'], isA<int>());
      j['la'] =
          DateTime.now().millisecondsSinceEpoch -
          Duration(hours: hours).inMilliseconds;
      await writeLocalPref(
        key,
        jsonEncode((await c.sealJson(dekA, j)).toJson()),
      );
    }

    // 9 時間ではまだ消えない
    await lastUsedHoursAgo(9);
    final early = SecretVault.forTest();
    await early.open('idle-a', dekA);
    expect(early.chats, hasLength(1), reason: '10 時間たっていなければ残る');
    early.close();

    // 11 時間たつと消える
    await lastUsedHoursAgo(11);

    // 開き直すと（ロックを解いたときも同じ確かめ方）、すべて消える
    final again = SecretVault.forTest();
    await again.open('idle-a', dekA);
    expect(again.chats, isEmpty);
    expect(again.invites, isEmpty);
    expect(await readLocalPref(key), isNull, reason: '端末の記録も消える');
    await b.sync();
    expect(chatB.closed, isTrue, reason: '相手には会話を終えたことが届く');
  });

  test('チャット ID で申し込み、相手が承認すると話せる（打ち間違い・自分の ID は断る）', () async {
    final a = SecretVault.forTest();
    final b = SecretVault.forTest();
    await a.open('id-a', c.randomBytes(32));
    await b.open('id-b', c.randomBytes(32));
    a.watch();
    b.watch();
    final idA = await a.myChatId();
    await b.myChatId();
    expect(idA, startsWith('s'));
    expect(idA, hasLength(55));
    expect(b.chatId, isNot(idA));

    // 打ち間違い・自分の ID は断る
    final typo =
        idA.substring(0, 20) + (idA[20] == 'a' ? 'b' : 'a') + idA.substring(21);
    await expectLater(b.startById(typo, 'B'), throwsA(isA<ApiException>()));
    await expectLater(a.startById(idA, 'A'), throwsA(isA<ApiException>()));

    // 区切りの入った ID でも申し込める
    final chatB = await b.startById(formatChatId(idA), 'びー');
    expect(chatB.waiting, isTrue);
    await expectLater(b.send(chatB, 'まだ送れない'), throwsA(isA<ApiException>()));

    await a.sync();
    expect(a.requests, hasLength(1));
    final request = a.requests.single;
    expect(request.peerName, 'びー');
    expect(request.check, chatB.check, reason: '確認の絵文字が二人で同じ');

    final chatA = await a.acceptRequest(request, 'えー');
    expect(a.requests, isEmpty);
    await b.sync();
    expect(chatB.waiting, isFalse);
    expect(chatB.peerName, 'えー');

    await b.send(chatB, 'こんにちは（ID から）');
    await a.sync();
    expect(chatA.messages.last.text, 'こんにちは（ID から）');
    await a.send(chatA, 'どうも');
    await b.sync();
    expect(chatB.messages.last.text, 'どうも');
    expect(
      [chatA.sendKey, chatA.recvKey, chatB.sendKey, chatB.recvKey],
      everyElement(isNull),
      reason: '最初の鍵は残さず、鍵の順送りで話す',
    );
    a.unwatch();
    b.unwatch();
  });

  test('鍵の交換のやり直し: 端末の状態を盗まれても、相手が 1 回返事をすると、それ以降は盗んだ状態で読めない', () async {
    final a = SecretVault.forTest();
    final b = SecretVault.forTest();
    await a.open('dr-a', c.randomBytes(32));
    await b.open('dr-b', c.randomBytes(32));
    final invite = await a.createInvite('A');
    final chatB = await b.join(invite.code, 'B');
    await a.sync();
    final chatA = a.chats.single;
    expect(chatA.dr, isNotNull, reason: '新しい会話は、鍵の交換のやり直しを使う');
    expect(chatB.dr, isNotNull);
    expect(chatA.waiting, isFalse, reason: '参加した側の最初の 1 通で、招待した側も送れるようになる');

    await a.send(chatA, '1');
    await b.sync();
    await b.send(chatB, '2');
    await a.sync();
    expect(chatA.messages.last.text, '2');

    Future<Map<String, dynamic>> capture() async {
      final items =
          (await api.post('/api/relay/boxes/${chatB.myBox}/fetch', {
                'key': chatB.myBoxKey,
              }, auth: false))['items']
              as List;
      expect(items, hasLength(1));
      return (items.single as Map).cast<String, dynamic>();
    }

    // B の端末の状態を、いま盗まれたとする
    final stolen = SecretChat.fromJson(
      (jsonDecode(jsonEncode(chatB.toJson())) as Map).cast<String, dynamic>(),
    );

    // 盗まれた直後の 1 通は、盗んだ状態で読める（盗まれたこと自体は本当）
    await a.send(chatA, '盗まれた直後');
    final m1 = await capture();
    expect(
      (await b.openWithStateForTest(
        stolen,
        m1['iv'] as String,
        m1['ct'] as String,
      ))?['t'],
      '盗まれた直後',
    );
    await b.sync();
    expect(chatB.messages.last.text, '盗まれた直後');

    // B が 1 回返事をする（新しい鍵で交換し直す）と、A のその後のメッセージは盗んだ状態では読めない
    await b.send(chatB, '返事');
    await a.sync();
    await a.send(chatA, '交換し直した後');
    final m2 = await capture();
    expect(
      await b.openWithStateForTest(
        stolen,
        m2['iv'] as String,
        m2['ct'] as String,
      ),
      isNull,
      reason: '乗っ取りからの回復',
    );
    await b.sync();
    expect(chatB.messages.last.text, '交換し直した後', reason: '本人はふつうに読める');
  });
}

Future<Process> _startTestServer() {
  final dir =
      Platform.environment['KAGI_SERVER_DIR'] ??
      '${Platform.environment['USERPROFILE'] ?? ''}\\ai\\secure-app\\server';
  return Process.start('node', [
    '$dir${Platform.pathSeparator}tools${Platform.pathSeparator}test-server.js',
    '--serve',
  ], workingDirectory: dir);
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

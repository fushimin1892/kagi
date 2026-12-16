library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/stream_server.dart';

class _FakeUpstream {
  _FakeUpstream(this._server, this._body) {
    _server.listen((req) async {
      requests++;
      final range = req.headers.value('range');
      lastRange = range;
      if (req.headers.value('authorization') != 'Bearer test-token') {
        req.response.statusCode = HttpStatus.unauthorized;
        await req.response.close();
        return;
      }
      if (range == null) {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(_body);
        await req.response.close();
        return;
      }
      final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range)!;
      final start = int.parse(m.group(1)!);
      final end = m.group(2)!.isEmpty
          ? _body.length - 1
          : int.parse(m.group(2)!);
      final to = end >= _body.length ? _body.length - 1 : end;
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        'content-range',
        'bytes $start-$to/${_body.length}',
      );
      req.response.add(Uint8List.sublistView(_body, start, to + 1));
      await req.response.close();
    });
  }

  final HttpServer _server;
  final Uint8List _body;

  int requests = 0;
  String? lastRange;

  String get url => 'http://127.0.0.1:${_server.port}/data';

  static Future<_FakeUpstream> start(Uint8List body) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    return _FakeUpstream(server, body);
  }

  Future<void> close() => _server.close(force: true);
}

Uint8List makePlain(int size) {
  final out = Uint8List(size);
  final rng = Random(20260925);
  for (var i = 0; i < size; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

Future<Uint8List> encryptAll(
  List<int> fileKey,
  List<int> fileNonce,
  Uint8List plain,
  int chunkSize,
) async {
  final parts = <List<int>>[];
  final chunks = (plain.length + chunkSize - 1) ~/ chunkSize;
  for (var i = 0; i < chunks; i++) {
    final from = i * chunkSize;
    final to = from + chunkSize > plain.length
        ? plain.length
        : from + chunkSize;
    parts.add(
      await c.encryptChunk(
        fileKey,
        fileNonce,
        i,
        Uint8List.sublistView(plain, from, to),
      ),
    );
  }
  return c.concatBytes(parts);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  const chunkSize = 4096;
  const totalSize = chunkSize * 5 + 1234;

  late Uint8List plain;
  late Uint8List cipher;
  late List<int> fileKey;
  late List<int> fileNonce;
  late _FakeUpstream upstream;
  late MediaStreamServer server;
  late String baseUrl;
  late HttpClient client;

  setUpAll(() async {
    plain = makePlain(totalSize);
    fileKey = c.randomBytes(32);
    fileNonce = c.makeFileNonce();
    cipher = await encryptAll(fileKey, fileNonce, plain, chunkSize);
    expect(cipher.length, c.encryptedSize(totalSize, chunkSize));

    upstream = await _FakeUpstream.start(cipher);
    server = await MediaStreamServer.instance();
    baseUrl = server.publish(
      StreamSource(
        id: 'test-source',
        upstreamUrl: upstream.url,
        headers: const {'authorization': 'Bearer test-token'},
        fileKey: fileKey,
        fileNonce: fileNonce,
        totalSize: totalSize,
        chunkSize: chunkSize,
        chunks: (totalSize + chunkSize - 1) ~/ chunkSize,
        mimeType: 'video/mp4',
      ),
    );
    client = HttpClient();
  });

  tearDownAll(() async {
    client.close(force: true);
    await MediaStreamServer.shutdown();
    await upstream.close();
  });

  Future<({int status, Uint8List body, HttpHeaders headers})> fetch(
    String? range,
  ) async {
    final req = await client.getUrl(Uri.parse(baseUrl));
    if (range != null) req.headers.set('range', range);
    final res = await req.close();
    final body = <int>[];
    await for (final chunk in res) {
      body.addAll(chunk);
    }
    return (
      status: res.statusCode,
      body: Uint8List.fromList(body),
      headers: res.headers,
    );
  }

  group('範囲の取り出し', () {
    test('範囲指定なしで全部返る', () async {
      final res = await fetch(null);
      expect(res.status, 200);
      expect(res.headers.value('accept-ranges'), 'bytes');
      expect(res.headers.value('content-type'), 'video/mp4');
      expect(res.headers.contentLength, totalSize);
      expect(res.body.length, totalSize);
      expect(res.body, plain);
    });

    test('どの境界でも平文が一致する', () async {
      final cases = <List<int>>[
        [0, 0],
        [0, 1],
        [0, chunkSize - 1],
        [0, chunkSize],
        [chunkSize - 1, chunkSize],
        [chunkSize, chunkSize * 2 - 1],
        [chunkSize - 10, chunkSize + 10],
        [chunkSize * 2 + 7, chunkSize * 4 + 9],
        [chunkSize * 5, totalSize - 1],
        [totalSize - 2, totalSize - 1],
        [totalSize - 1, totalSize - 1],
        [0, totalSize - 1],
      ];
      for (final range in cases) {
        final start = range[0];
        final end = range[1];
        final res = await fetch('bytes=$start-$end');
        expect(res.status, 206, reason: 'bytes=$start-$end');
        expect(
          res.headers.value('content-range'),
          'bytes $start-$end/$totalSize',
          reason: 'bytes=$start-$end',
        );
        expect(res.body.length, end - start + 1, reason: 'bytes=$start-$end');
        expect(
          res.body,
          Uint8List.sublistView(plain, start, end + 1),
          reason: 'bytes=$start-$end の中身が違う',
        );
      }
    });

    test('終端を省いた範囲は最後まで返る', () async {
      final start = chunkSize * 3 + 100;
      final res = await fetch('bytes=$start-');
      expect(res.status, 206);
      expect(
        res.headers.value('content-range'),
        'bytes $start-${totalSize - 1}/$totalSize',
      );
      expect(res.body, Uint8List.sublistView(plain, start));
    });

    test('末尾からの指定（suffix range）も返る', () async {
      final res = await fetch('bytes=-2048');
      expect(res.status, 206);
      expect(res.body.length, 2048);
      expect(res.body, Uint8List.sublistView(plain, totalSize - 2048));
    });

    test('終端を超えた指定は最後で打ち切られる', () async {
      final start = totalSize - 100;
      final res = await fetch('bytes=$start-999999');
      expect(res.status, 206);
      expect(
        res.headers.value('content-range'),
        'bytes $start-${totalSize - 1}/$totalSize',
      );
      expect(res.body, Uint8List.sublistView(plain, start));
    });

    test('範囲外の開始位置は 416 になる', () async {
      final res = await fetch('bytes=$totalSize-');
      expect(res.status, 416);
      expect(res.headers.value('content-range'), 'bytes */$totalSize');
    });

    test('順不同でも飛ばし見でも一致する（早送りの真似）', () async {
      final rng = Random(7);
      for (var n = 0; n < 25; n++) {
        final start = rng.nextInt(totalSize);
        final len = 1 + rng.nextInt(chunkSize * 2);
        final end = (start + len - 1) >= totalSize
            ? totalSize - 1
            : start + len - 1;
        final res = await fetch('bytes=$start-$end');
        expect(res.status, 206, reason: 'bytes=$start-$end');
        expect(
          res.body,
          Uint8List.sublistView(plain, start, end + 1),
          reason: '$n 回目 bytes=$start-$end',
        );
      }
    });
  });

  group('身元の確認', () {
    test('登録していない URL は 404', () async {
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/v/知らない'),
      );
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, 404);
    });

    test('unpublish すると開けなくなる', () async {
      final gone = server.publish(
        StreamSource(
          id: 'temporary',
          upstreamUrl: upstream.url,
          headers: const {'authorization': 'Bearer test-token'},
          fileKey: fileKey,
          fileNonce: fileNonce,
          totalSize: totalSize,
          chunkSize: chunkSize,
          chunks: (totalSize + chunkSize - 1) ~/ chunkSize,
          mimeType: 'video/mp4',
        ),
      );
      final before = await (await client.getUrl(Uri.parse(gone))).close();
      await before.drain<void>();
      expect(before.statusCode, 200);

      server.unpublish('temporary');

      final after = await (await client.getUrl(Uri.parse(gone))).close();
      await after.drain<void>();
      expect(after.statusCode, 404);
    });

    test('HEAD は長さだけ答える', () async {
      final req = await client.openUrl('HEAD', Uri.parse(baseUrl));
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, 200);
      expect(res.headers.contentLength, totalSize);
    });
  });

  group('取りに行く回数', () {
    test('同じところを続けて見ても上流を叩き直さない', () async {
      final before = upstream.requests;
      for (var i = 0; i < 8; i++) {
        final res = await fetch('bytes=${i * 64}-${i * 64 + 63}');
        expect(res.body, Uint8List.sublistView(plain, i * 64, i * 64 + 64));
      }
      expect(upstream.requests - before, lessThanOrEqualTo(1));
    });

    test('頭出しに動画全体は落ちてこない', () async {
      final counted = await _FakeUpstream.start(cipher);
      final id = 'counting';
      final url = server.publish(
        StreamSource(
          id: id,
          upstreamUrl: counted.url,
          headers: const {'authorization': 'Bearer test-token'},
          fileKey: fileKey,
          fileNonce: fileNonce,
          totalSize: totalSize,
          chunkSize: chunkSize,
          chunks: (totalSize + chunkSize - 1) ~/ chunkSize,
          mimeType: 'video/mp4',
        ),
      );
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('range', 'bytes=0-1023');
      final res = await req.close();
      await res.drain<void>();

      expect(counted.requests, 1);
      final m = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(counted.lastRange!)!;
      final fetched = int.parse(m.group(2)!) - int.parse(m.group(1)!) + 1;
      expect(fetched, lessThanOrEqualTo((chunkSize + c.tagBytes) * 2));

      server.unpublish(id);
      await counted.close();
    });
  });

  group('壊れたときの振る舞い', () {
    Future<int> statusFor(
      String id,
      StreamSource Function(String url) build,
    ) async {
      final fake = await _FakeUpstream.start(cipher);
      final url = server.publish(build(fake.url));
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('range', 'bytes=0-1023');
      final res = await req.close();
      final body = <int>[];
      await for (final chunk in res) {
        body.addAll(chunk);
      }
      expect(
        body.length >= 1024 &&
            listEquals(body.sublist(0, 16), plain.sublist(0, 16)),
        isFalse,
        reason: '$id で平文が出てしまった',
      );
      server.unpublish(id);
      await fake.close();
      return res.statusCode;
    }

    test('鍵が違えば 502 になり、平文は出てこない', () async {
      final status = await statusFor(
        'wrong-key',
        (url) => StreamSource(
          id: 'wrong-key',
          upstreamUrl: url,
          headers: const {'authorization': 'Bearer test-token'},
          fileKey: c.randomBytes(32),
          fileNonce: fileNonce,
          totalSize: totalSize,
          chunkSize: chunkSize,
          chunks: (totalSize + chunkSize - 1) ~/ chunkSize,
          mimeType: 'video/mp4',
        ),
      );
      expect(status, 502);
    });

    test('上流が断っても 502 になり、平文は出てこない', () async {
      final status = await statusFor(
        'no-token',
        (url) => StreamSource(
          id: 'no-token',
          upstreamUrl: url,
          headers: const {'authorization': 'Bearer 違うトークン'},
          fileKey: fileKey,
          fileNonce: fileNonce,
          totalSize: totalSize,
          chunkSize: chunkSize,
          chunks: (totalSize + chunkSize - 1) ~/ chunkSize,
          mimeType: 'video/mp4',
        ),
      );
      expect(status, 502);
    });
  });

  test('JSON でやり取りしていない（生のバイトが返る）', () async {
    final res = await fetch('bytes=0-15');
    expect(
      () => jsonDecode(utf8.decode(res.body, allowMalformed: true)),
      throwsA(anything),
    );
  });
}

library;

// Tor の入り口（HTTP CONNECT）に通信を通す仕組みを、手元の小さな CONNECT プロキシで確かめる
// （本物のサーバーにつなぐので KAGI_NET_TEST=1 のときだけ）
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/kagi_http.dart';
import 'package:kagi/src/tor.dart';

void main() {
  final skip = Platform.environment['KAGI_NET_TEST'] == '1'
      ? false
      : 'KAGI_NET_TEST=1 のときだけ（インターネットにつなぐため）';

  test('Tor が動いていれば、Kagi への通信はすべて入り口（CONNECT）を通り、証明書の固定も効く', () async {
    final seen = <String>[];
    final proxy = await ServerSocket.bind('127.0.0.1', 0);
    proxy.listen((client) async {
      final buf = <int>[];
      late StreamSubscription<List<int>> sub;
      sub = client.listen((data) async {
        buf.addAll(data);
        final head = latin1.decode(buf);
        final end = head.indexOf('\r\n\r\n');
        if (end < 0) return;
        sub.pause();
        final target = head.split(' ')[1];
        seen.add(target);
        final hp = target.split(':');
        final upstream = await Socket.connect(hp[0], int.parse(hp[1]));
        client.add(
          latin1.encode('HTTP/1.1 200 Connection established\r\n\r\n'),
        );
        upstream.listen(client.add, onDone: client.destroy, onError: (_) {});
        sub.onData(upstream.add);
        sub.onDone(upstream.destroy);
        sub.resume();
      });
    });

    KagiTor.tunnelPort = proxy.port;
    final client = createKagiHttpClient();
    try {
      final res = await client.get(
        Uri.parse('https://videoplz.duckdns.org/api/health'),
      );
      expect(res.statusCode, 200);
      expect(seen, contains('videoplz.duckdns.org:443'), reason: '入り口を通った');
    } finally {
      client.close();
      KagiTor.tunnelPort = null;
      await proxy.close();
    }
  }, skip: skip);

  test('端末の中（127.0.0.1）への通信は、入り口を通さない', () async {
    final local = await HttpServer.bind('127.0.0.1', 0);
    local.listen(
      (r) => r.response
        ..write('ok')
        ..close(),
    );
    KagiTor.tunnelPort = 1; // 使われたら失敗する番号
    final client = createKagiHttpClient();
    try {
      final res = await client.get(
        Uri.parse('http://127.0.0.1:${local.port}/'),
      );
      expect(res.body, 'ok');
    } finally {
      client.close();
      KagiTor.tunnelPort = null;
      await local.close(force: true);
    }
  });
}

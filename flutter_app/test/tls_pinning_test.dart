library;

// 証明書の固定を、本物のサーバーにつないで確かめる（インターネットが要るので、KAGI_NET_TEST=1 のときだけ）
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kagi/src/kagi_http.dart';
import 'package:kagi/src/tls_roots.dart';

void main() {
  final skip = Platform.environment['KAGI_NET_TEST'] == '1'
      ? false
      : 'KAGI_NET_TEST=1 のときだけ（インターネットにつなぐため）';

  HttpClient pinnedOnly() => HttpClient(
    context: SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(utf8.encode(letsEncryptRootsPem)),
  );

  test('Kagi のサーバーには、固定した認証局だけでつながる', () async {
    final client = createKagiHttpClient();
    final res = await client.get(
      Uri.parse('https://videoplz.duckdns.org/api/health'),
    );
    client.close();
    expect(res.statusCode, 200);
  }, skip: skip);

  test('Let\'s Encrypt 以外の認証局の証明書は信用しない', () async {
    final c = pinnedOnly();
    try {
      await expectLater(
        () async => (await (await c.getUrl(
          Uri.parse('https://www.google.com/'),
        )).close()).drain<void>(),
        throwsA(isA<HandshakeException>()),
      );
    } finally {
      c.close(force: true);
    }
  }, skip: skip);

  test('固定していない宛先には、ふつうにつながる', () async {
    final client = createKagiHttpClient();
    final res = await client.get(Uri.parse('https://www.google.com/'));
    client.close();
    expect(res.statusCode, lessThan(500));
  }, skip: skip);

  test('入れた大もとの証明書は 4 つ（X1・X2・YE・YR）', () {
    expect('BEGIN CERTIFICATE'.allMatches(letsEncryptRootsPem).length, 4);
    expect(kagiPinnedHosts, contains('videoplz.duckdns.org'));
    // http パッケージを使っていることの確認（未使用の import を避ける）
    expect(http.Client, isNotNull);
  });
}

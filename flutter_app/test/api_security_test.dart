import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kagi/src/api.dart';

class _SlowBodyClient extends http.BaseClient {
  final body = StreamController<List<int>>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(body.stream, 200);

  @override
  void close() {
    body.close();
  }
}

void main() {
  test('サーバーは HTTPS を既定にし HTTP はループバックだけ許可する', () {
    expect(KagiApi.normalizeServerUrl('example.com/'), 'https://example.com');
    expect(
      KagiApi.normalizeServerUrl('https://example.com'),
      'https://example.com',
    );
    expect(
      KagiApi.normalizeServerUrl('http://127.0.0.1:8080'),
      'http://127.0.0.1:8080',
    );
    expect(
      KagiApi.normalizeServerUrl('http://localhost:8080'),
      'http://localhost:8080',
    );
    for (final url in [
      'http://example.com',
      'http://192.168.1.2',
      'https://user:pw@example.com',
      'https://example.com?key=value',
      'https://example.com#secret',
      'https://example.com/api',
      'ftp://example.com',
    ]) {
      expect(
        KagiApi.normalizeServerUrl(url, allowLocalHttp: false),
        isNull,
        reason: url,
      );
    }
    expect(
      KagiApi.normalizeServerUrl('http://192.168.1.2', allowLocalHttp: true),
      'http://192.168.1.2',
    );
    expect(
      KagiApi.normalizeServerUrl('http://example.com', allowLocalHttp: true),
      isNull,
    );
  });

  test('保存済み設定も安全でない接続先を拒否する', () {
    final client = KagiApi();
    addTearDown(client.close);
    expect(
      () => client.baseUrl = 'http://example.com',
      throwsA(isA<ApiException>()),
    );
  });

  test('応答ヘッダーの後に本文が止まってもタイムアウトする', () async {
    final transport = _SlowBodyClient();
    final client = KagiApi(client: transport)..baseUrl = 'https://example.com';
    addTearDown(client.close);
    await expectLater(
      client.get('/api/records', timeout: const Duration(milliseconds: 30)),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'timeout')),
    );
  });
}

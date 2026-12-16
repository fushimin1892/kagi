import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kagi/src/api.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/storage.dart';

class _FixedClient extends http.BaseClient {
  _FixedClient(this.status, this.body);

  final int status;
  final Map<String, dynamic> body;
  final List<String?> sentAuth = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sentAuth.add(request.headers['authorization']);
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      status,
      headers: {'content-type': 'application/json'},
    );
  }
}

KagiApi _apiReturning(int status, String code) {
  final a = KagiApi(
    client: _FixedClient(status, {'error': code, 'message': 'x'}),
  );
  a.baseUrl = 'https://kagi.example.com';
  return a;
}

void main() {
  group('ログインが無効になったことの検知', () {
    for (final code in ['no_token', 'bad_token', 'expired', 'no_user']) {
      test('401 $code で知らせる', () async {
        final a = _apiReturning(401, code);
        a.token = 'tok';
        ApiException? lost;
        a.onSessionLost = (e) => lost = e;
        await expectLater(a.get('/api/records'), throwsA(isA<ApiException>()));
        expect(lost?.code, code);
      });
    }

    test('パスワード違い（bad_credentials）では知らせない', () async {
      final a = _apiReturning(401, 'bad_credentials');
      a.token = 'tok';
      var called = false;
      a.onSessionLost = (_) => called = true;
      await expectLater(
        a.post('/api/auth/password', {}),
        throwsA(isA<ApiException>()),
      );
      expect(called, isFalse);
    });

    test('ログインしていない呼び出し（auth: false）では知らせない', () async {
      final a = _apiReturning(401, 'bad_token');
      a.token = 'tok';
      var called = false;
      a.onSessionLost = (_) => called = true;
      await expectLater(
        a.post('/api/auth/login', {}, auth: false),
        throwsA(isA<ApiException>()),
      );
      expect(called, isFalse);
    });

    test('応答が届く前にトークンが替わっていたら知らせない（新しいログインを消さない）', () async {
      final a = _apiReturning(401, 'bad_token');
      a.token = 'old';
      var called = false;
      a.onSessionLost = (_) => called = true;
      final pending = a.get('/api/records');
      a.token = 'new';
      await expectLater(pending, throwsA(isA<ApiException>()));
      expect(called, isFalse);
    });

    test('500 などでは知らせない', () async {
      final a = _apiReturning(500, 'bad_token');
      a.token = 'tok';
      var called = false;
      a.onSessionLost = (_) => called = true;
      await expectLater(a.get('/api/records'), throwsA(isA<ApiException>()));
      expect(called, isFalse);
    });
  });

  group('PIN の持ち主の見分け', () {
    test('鍵の印は同じ鍵なら同じ・違う鍵なら違う・鍵そのものを含まない', () async {
      final a = c.randomBytes(32);
      final b = c.randomBytes(32);
      final ca = await c.keyCheck(a);
      expect(await c.keyCheck(a), ca);
      expect(await c.keyCheck(b), isNot(ca));
      expect(ca.contains(c.toBase64(a)), isFalse);
      expect(c.fromBase64(ca).length, 16);
    });

    test('新しい形式の PIN 記録にはメールアドレスを入れず、持ち主の印を保存する', () async {
      final record = PinRecord(
        email: '',
        salt: 'c2FsdA==',
        iterations: 1,
        wrapped: await c.seal(c.randomBytes(32), c.randomBytes(32)),
        failures: 0,
        userId: 'u1',
        keyCheck: 'k1',
      );
      final json = jsonEncode(record.toJson());
      expect(json.contains('@'), isFalse);
      final back = PinRecord.fromJson(jsonDecode(json) as Map<String, dynamic>);
      expect(back.userId, 'u1');
      expect(back.keyCheck, 'k1');
      expect(back.copyWith(failures: 2).keyCheck, 'k1');
    });

    test('古い形式の PIN 記録は印が空として読める（ログイン時に捨てられる）', () {
      final back = PinRecord.fromJson({
        'email': 'old@example.com',
        'salt': 'c2FsdA==',
        'iterations': 1,
        'wrapped': {'iv': 'AAAAAAAAAAAAAAAA', 'ct': 'AAAA'},
        'failures': 0,
      });
      expect(back.keyCheck, isEmpty);
      expect(back.userId, isEmpty);
    });
  });
}

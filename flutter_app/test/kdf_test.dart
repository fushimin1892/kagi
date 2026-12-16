import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/argon2_stub.dart';
import 'package:kagi/src/crypto.dart' as c;

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('Argon2id が標準の実装（Node.js の crypto.argon2）と同じ値を出す', () async {
    final out = await platformArgon2id(
      password: c.utf8Bytes('correct horse battery'),
      salt: List.filled(16, 1),
      memoryKiB: 65536,
      iterations: 3,
      parallelism: 1,
    );
    expect(
      hex(out),
      'f56c8a697a93cf18e467c1d85a0ec9e40b78482157ad4993231bf4f06af03719',
    );
  });

  test('同じパスワードでも v1（PBKDF2）と v2（Argon2id）は別の鍵になる', () async {
    final v1 = await c.deriveAccountKeys(
      'a@example.com',
      'Pw-1234567890!',
      const c.KdfParams.pbkdf2(120000),
    );
    final v2 = await c.deriveAccountKeys(
      'a@example.com',
      'Pw-1234567890!',
      c.KdfParams.current,
    );
    expect(v1.authKey == v2.authKey, isFalse);
    expect(hex(v1.masterKey) == hex(v2.masterKey), isFalse);
  });

  test('サーバーが弱いやり方を返しても受け付けない', () {
    expect(
      () => c.KdfParams.fromServer({'iterations': 1000}),
      throwsFormatException,
    );
    expect(
      () => c.KdfParams.fromServer({
        'kdf': {
          'version': 2,
          'memory': 1024,
          'iterations': 1,
          'parallelism': 1,
        },
      }),
      throwsFormatException,
    );
    final ok = c.KdfParams.fromServer({
      'iterations': 120000,
      'kdf': {'version': 2, 'memory': 65536, 'iterations': 3, 'parallelism': 1},
    });
    expect(ok.version, 2);
    expect(ok.isCurrent, isTrue);
    expect(c.KdfParams.fromServer({'iterations': 120000}).isCurrent, isFalse);
  });
}

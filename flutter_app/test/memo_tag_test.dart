import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;

void main() {
  // サーバー（routes/admin.js の crypto.pbkdf2Sync）と同じ印になること
  test('メモの合言葉の印がサーバーと一致する', () async {
    final salt = c.fromBase64('AAECAwQFBgcICQoLDA0ODw==');
    final mark = await c.memoTagMark(' ひみつのへや77 ', 3, salt, 1000);
    expect(c.toBase64(mark), 'b+kSVma7EMN3iFQZA9OTgyo2oARrsw9NDnqtUym0k1E=');
  });

  test('色が違えば印も違う', () async {
    final salt = c.fromBase64('AAECAwQFBgcICQoLDA0ODw==');
    final mark = await c.memoTagMark('ひみつのへや77', 2, salt, 1000);
    expect(
      c.toBase64(mark),
      isNot('b+kSVma7EMN3iFQZA9OTgyo2oARrsw9NDnqtUym0k1E='),
    );
  });
}

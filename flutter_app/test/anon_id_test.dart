import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/anon_id.dart';

void main() {
  test('ID は k と 26 文字（base32）で、毎回ちがう', () {
    final ids = {for (var i = 0; i < 200; i++) generateAnonId()};
    expect(ids, hasLength(200));
    for (final id in ids) {
      expect(isAnonId(id), isTrue, reason: id);
    }
  });

  test('区切りや大文字・空白があっても、同じ ID として扱う', () {
    final id = generateAnonId();
    final shown = formatAnonId(id);
    expect(shown.split('-'), hasLength(3));
    expect(normalizeAccountName(shown), id);
    expect(normalizeAccountName(' ${shown.toUpperCase()} '), id);
    expect(normalizeAccountName(shown.replaceAll('-', ' ')), id);
  });

  test('メールアドレスはそのまま', () {
    expect(normalizeAccountName(' You@Example.com '), 'You@Example.com');
  });
}

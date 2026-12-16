import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;

void main() {
  group('Padmé の切り上げ', () {
    test('元より小さくならず、増えるのは 12% 以下', () {
      for (final n in [
        257,
        1000,
        4097,
        65537,
        1048577,
        123456789,
        5368709121, // 5GB（ブラウザ版のビット演算が使えない大きさ）
        53687091201,
      ]) {
        final p = c.paddedLength(n);
        expect(p, greaterThanOrEqualTo(n));
        expect((p - n) / n, lessThanOrEqualTo(0.12), reason: '$n → $p');
      }
    });

    test('近い大きさは同じ段にまとまる', () {
      final sizes = {
        for (var n = 1000000; n < 1100000; n += 997) c.paddedLength(n),
      };
      expect(sizes.length, lessThan(10));
    });

    test('小さいものは最小の段にそろう', () {
      expect(c.paddedLength(1), 256);
      expect(c.paddedLength(256), 256);
    });
  });

  group('封をした JSON', () {
    test('空白で段にそろえても、元どおり読める', () async {
      final key = c.randomBytes(32);
      final short = await c.sealJson(key, {'t': 'a'});
      final longer = await c.sealJson(key, {'t': 'abcdefghijklmnopqrstuvwxyz'});
      expect(
        c.fromBase64(short.ct).length,
        c.fromBase64(longer.ct).length,
        reason: '短いメモの長さが暗号文から分かります',
      );
      expect(await c.openJson(key, longer), {
        't': 'abcdefghijklmnopqrstuvwxyz',
      });
      // 古いアプリや共有ページ（JSON.parse）も末尾の空白をそのまま読める
      final raw = utf8.decode(await c.open(key, short));
      expect(jsonDecode(raw), {'t': 'a'});
    });

    test('チャットのふつうの長さのメッセージは、すべて同じ大きさになる', () async {
      final key = c.randomBytes(32);
      final sizes = <int>{};
      for (final t in ['はい', 'x' * 500, 'あ' * 1300]) {
        final s = await c.sealJson(
          key,
          {'t': t},
          limit: 46 * 1024,
          minimum: 4096,
        );
        sizes.add(c.fromBase64(s.ct).length);
      }
      expect(sizes, {4096 + c.tagBytes});
    });

    test('上限を超えるところまでは詰めない', () async {
      final key = c.randomBytes(32);
      final big = 'x' * 45000;
      // 元は 45008 バイト、段は 45056 バイト。上限 45030 ならそこで止める
      final sealed = await c.sealJson(key, {'t': big}, limit: 45030);
      expect(c.fromBase64(sealed.ct).length - c.tagBytes, 45030);
      expect((await c.openJson(key, sealed))['t'], big);
    });
  });
}

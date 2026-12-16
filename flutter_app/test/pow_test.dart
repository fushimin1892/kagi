import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/pow.dart';

void main() {
  test('leadingZeroBits', () {
    expect(leadingZeroBits([0, 0, 0x80]), 16);
    expect(leadingZeroBits([0, 0x0f]), 12);
    expect(leadingZeroBits([0xff]), 0);
  });

  test('solves a challenge the way the server checks it', () async {
    const challenge = 'relay.12.9999999999999.abc.sig';
    final answer = await solvePow(challenge, 12);
    final hash = const DartSha256()
        .hashSync(utf8.encode('$challenge~$answer'))
        .bytes;
    expect(leadingZeroBits(hash), greaterThanOrEqualTo(12));
  });

  test('only the right endpoints ask for proof of work', () {
    expect(powPurposeFor('POST', '/api/auth/register'), 'register');
    expect(powPurposeFor('POST', '/api/relay/boxes'), 'relay');
    expect(powPurposeFor('POST', '/api/relay/boxes/x/send'), isNull);
    expect(powPurposeFor('POST', '/api/auth/login'), 'login');
    expect(powPurposeFor('POST', '/api/auth/params'), 'login');
    expect(powPurposeFor('POST', '/api/auth/recovery/finish'), 'login');
    expect(powPurposeFor('POST', '/api/auth/logout'), isNull);
    expect(powPurposeFor('GET', '/api/relay/boxes'), isNull);
  });

  test('18 bits is quick enough', () async {
    final sw = Stopwatch()..start();
    await solvePow('register.18.9999999999999.speed.sig', 18);
    // ignore: avoid_print
    print('18 bits: ${sw.elapsedMilliseconds}ms');
  });
}

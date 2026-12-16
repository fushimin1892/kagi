import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/kagi_http_io.dart';
import 'package:kagi/src/tls_roots.dart';

void main() {
  final der = base64.decode(
    kagiOnionCertPem
        .replaceAll(RegExp(r'-----[A-Z ]+-----'), '')
        .replaceAll(RegExp(r'\s'), ''),
  );

  test('the embedded .onion certificate is accepted', () {
    expect(sameOnionCert(der), isTrue);
  });

  test('the public key is found inside the certificate', () {
    final spki = spkiOf(der)!;
    expect(spki.first, 0x30);
    // P-256 の公開鍵（SubjectPublicKeyInfo）は 91 バイト
    expect(spki.length, 91);
  });

  test('a renewed certificate with the same key is accepted', () {
    // 鍵の外（有効期限などがある所）が変わっても、鍵が同じなら通す
    final spki = spkiOf(der)!;
    final at = _indexOf(der, spki);
    final renewed = List<int>.of(der);
    renewed[at - 3] ^= 1; // subject の最後のあたり（鍵の外）
    expect(sameOnionCert(renewed), isTrue);
  });

  test('any other key is refused', () {
    final spki = spkiOf(der)!;
    final at = _indexOf(der, spki);
    final changed = List<int>.of(der);
    changed[at + spki.length - 5] ^= 1; // 公開鍵の中
    expect(sameOnionCert(changed), isFalse);
    expect(sameOnionCert(der.sublist(1)), isFalse);
    expect(sameOnionCert(const []), isFalse);
  });
}

int _indexOf(List<int> haystack, List<int> needle) {
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  return -1;
}

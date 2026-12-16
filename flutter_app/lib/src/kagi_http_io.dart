library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'tls_roots.dart';
import 'tor.dart';

http.Client createKagiHttpClient() => _PinnedRouting(kagiPinnedHosts);

/// Kagi のサーバー（https）への接続だけ、信用する認証局を Let's Encrypt にしぼる。
/// それ以外（この端末の中の再生用サーバーや、検証用のサーバー）は、ふつうに接続する
class _PinnedRouting extends http.BaseClient {
  _PinnedRouting(this.hosts);

  final Set<String> hosts;
  late final http.Client _plain = IOClient(_viaTor(HttpClient()));
  http.Client? _pinned;
  http.Client? _onion;

  /// .onion への接続: サーバーが作った証明書だけを信用する（Tor の入り口を通る）。
  /// iPhone は有効期限の長い自作の証明書を OS の側で断るので、そのときは
  /// 届いた証明書が埋め込んだものと 1 バイトも違わないことを自分で確かめて通す
  http.Client get _onionClient => _onion ??= IOClient(
    _viaTor(
      HttpClient(
          context: SecurityContext(withTrustedRoots: false)
            ..setTrustedCertificatesBytes(utf8.encode(kagiOnionCertPem)),
        )
        ..badCertificateCallback = (cert, host, port) =>
            host == kagiOnionHost && sameOnionCert(cert.der),
    ),
  );

  http.Client get _pinnedClient => _pinned ??= IOClient(
    _viaTor(
      HttpClient(
        context: SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(utf8.encode(letsEncryptRootsPem)),
      ),
    ),
  );

  /// Tor が動いていれば、この端末の外への通信を Tor の入り口（HTTP CONNECT）に通す。
  /// 端末の中（動画の再生用の小さなサーバー）は、そのまま
  static HttpClient _viaTor(HttpClient client) => client
    ..findProxy = (uri) {
      final port = KagiTor.tunnelPort;
      final local = uri.host == '127.0.0.1' || uri.host == 'localhost';
      return port == null || local ? 'DIRECT' : 'PROXY 127.0.0.1:$port';
    };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final url = request.url;
    if (url.scheme == 'https' && url.host == kagiOnionHost) {
      return _onionClient.send(request);
    }
    final pin = url.scheme == 'https' && hosts.contains(url.host);
    return (pin ? _pinnedClient : _plain).send(request);
  }

  @override
  void close() {
    _pinned?.close();
    _onion?.close();
    _plain.close();
  }
}

// .onion の証明書は 1 年ごとに作り直す（鍵は同じまま）。照合は証明書の中の公開鍵（SPKI）で行うので、
// 作り直してもアプリを入れ直さなくてよい。偽物は鍵を持てないので通らない
final List<int>? _onionSpki = spkiOf(
  base64.decode(
    kagiOnionCertPem
        .replaceAll(RegExp(r'-----[A-Z ]+-----'), '')
        .replaceAll(RegExp(r'\s'), ''),
  ),
);

/// 届いた証明書の公開鍵が、アプリに埋め込んだ .onion の証明書の公開鍵とまったく同じか
bool sameOnionCert(List<int> der) {
  final want = _onionSpki;
  final got = spkiOf(der);
  if (want == null || got == null || got.length != want.length) return false;
  var diff = 0;
  for (var i = 0; i < got.length; i++) {
    diff |= got[i] ^ want[i];
  }
  return diff == 0;
}

/// X.509 証明書（DER）から、公開鍵の部分（subjectPublicKeyInfo）をそのまま取り出す。読めなければ null
List<int>? spkiOf(List<int> der) {
  // 1 つの要素（型・長さ・中身）を読む。返すのは [中身の始まり, 中身の終わり]
  List<int>? element(int at, int limit) {
    if (at + 2 > limit) return null;
    var len = der[at + 1];
    var head = 2;
    if (len & 0x80 != 0) {
      final n = len & 0x7f;
      if (n == 0 || n > 3 || at + 2 + n > limit) return null;
      len = 0;
      for (var i = 0; i < n; i++) {
        len = (len << 8) | der[at + 2 + i];
      }
      head += n;
    }
    final start = at + head;
    final end = start + len;
    if (end > limit) return null;
    return [start, end];
  }

  try {
    final cert = element(0, der.length);
    if (cert == null || der[0] != 0x30) return null;
    final tbs = element(cert[0], cert[1]);
    if (tbs == null || der[cert[0]] != 0x30) return null;
    var at = tbs[0];
    // version [0]（あれば）, serialNumber, signature, issuer, validity, subject を読み飛ばす
    if (der[at] == 0xa0) at = element(at, tbs[1])![1];
    for (var i = 0; i < 5; i++) {
      at = element(at, tbs[1])![1];
    }
    if (der[at] != 0x30) return null;
    final spki = element(at, tbs[1]);
    if (spki == null) return null;
    return der.sublist(at, spki[1]);
  } catch (_) {
    return null;
  }
}

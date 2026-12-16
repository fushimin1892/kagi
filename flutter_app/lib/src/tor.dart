library;

// Android 版に組み込んだ Tor。アプリを開いている間、サーバーとの通信をすべて Tor 経由にする
// （サーバーにも回線業者にも、IP アドレスが分からない）。ブラウザ版は、ページの側から経路を変えられないので使わない

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'local_prefs.dart';

class KagiTor {
  const KagiTor._();

  static const _channel = MethodChannel('kagi/tor');
  static const _offKey = 'kagi.tor.off';

  /// Tor の入り口（HTTP CONNECT）の番号。決まっていれば、通信はすべてそこを通る
  static int? tunnelPort;

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static bool get active => tunnelPort != null;

  /// 使うかどうか（既定は使う）
  static Future<bool> enabled() async =>
      supported && (await readLocalPref(_offKey)) != '1';

  static Future<void> setEnabled(bool on) =>
      writeLocalPref(_offKey, on ? null : '1');

  static const _bridgesKey = 'kagi.tor.bridges';

  /// ブリッジ（Snowflake）を使っているか
  static bool usingBridges = false;

  /// 前回、ブリッジでないとつながらなかったか（次からは最初からブリッジを使う）
  static Future<bool> bridgesRemembered() async =>
      (await readLocalPref(_bridgesKey)) == '1';

  static Future<void> rememberBridges(bool on) =>
      writeLocalPref(_bridgesKey, on ? '1' : null);

  /// Tor を遮断している回線向けに、Snowflake を通すよう切り替える（Tor は動かしたまま）
  static Future<void> useBridges() async {
    await _channel
        .invokeMethod<bool>('useBridges')
        .timeout(const Duration(seconds: 45));
    usingBridges = true;
  }

  /// つながらなかったときの診断（どこで止まったか。IP アドレスなどは入らない）。分からなければ null
  static Future<String?> diagnostics() async {
    if (!supported) return null;
    try {
      return await _channel
          .invokeMethod<String>('diagnostics')
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      return null;
    }
  }

  /// Tor を動かして、入り口が使えるようになるまで待つ
  static Future<int> start({
    Duration timeout = const Duration(seconds: 120),
  }) async {
    final port = await _channel.invokeMethod<int>('start').timeout(timeout);
    if (port == null || port <= 0) {
      throw StateError('Tor の入り口を開けませんでした');
    }
    tunnelPort = port;
    return port;
  }
}

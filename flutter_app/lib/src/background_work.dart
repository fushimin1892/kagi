library;

// 動画の送信・取得の間は、アプリを裏に回しても続ける。
// Android は前面サービス（通知が出る）、iPhone は OS に許された時間だけ続けられる。ブラウザ版は何もしない

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

class BackgroundWork {
  const BackgroundWork._();

  static const _channel = MethodChannel('kagi/background');
  static final Set<String> _reasons = {};

  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// 省電力モードか、通信量を気にする回線（モバイル回線など）か。分からなければ false
  static Future<bool> shouldSave() async {
    if (!_supported) return false;
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('saver');
      return r?['lowPower'] == true || r?['metered'] == true;
    } catch (_) {
      return false;
    }
  }

  /// [reason] ごとに始める・終える。どれか 1 つでも続いていれば動かし続ける
  static Future<void> set(String reason, bool on) async {
    if (!_supported) return;
    final before = _reasons.isNotEmpty;
    if (on) {
      _reasons.add(reason);
    } else {
      _reasons.remove(reason);
    }
    final after = _reasons.isNotEmpty;
    if (before == after) return;
    try {
      await _channel.invokeMethod<bool>(after ? 'begin' : 'end');
    } catch (_) {}
  }
}

library;

// 通信量の偽装。アプリを開いて使っている間、ときどき（平均 40 秒ごと、間隔はばらばら）
// 読み捨てのやり取りを混ぜる。外から通信を見ている人には、本当の操作がいつ・どれだけあったかが埋もれて分かりにくくなる。
// サーバーは中身を捨て、保存も記録もしない。管理画面の転送量・保存容量にも数えない。
// 使う通信量は 1 時間あたり 1〜2MB ほど。省電力モードやモバイル回線のときは、間隔を 4 倍・大きさを 1/4 にして
// 0.1MB ほどに抑える（電池と通信量の節約）。設定で切れる

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'api.dart';
import 'background_work.dart';
import 'local_prefs.dart';

class CoverTraffic {
  CoverTraffic._();

  static final CoverTraffic instance = CoverTraffic._();
  static const _offKey = 'kagi.cover.off';

  final _random = Random.secure();
  Timer? _timer;
  bool _wanted = false;

  /// 使うかどうか（既定は使う）
  static Future<bool> enabled() async => (await readLocalPref(_offKey)) != '1';

  static Future<void> setEnabled(bool on) async {
    await writeLocalPref(_offKey, on ? null : '1');
    if (!on) instance._stop();
    if (on && instance._wanted) unawaited(instance._schedule());
  }

  /// 使っている間（ログイン済みで、画面が前にある）だけ動かす
  Future<void> update({required bool active}) async {
    _wanted = active;
    if (!active) return _stop();
    if (_timer != null || _scheduling) return;
    if (!await enabled()) return;
    if (_wanted) unawaited(_schedule());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  bool _saving = false;
  bool _scheduling = false;

  Future<void> _schedule() async {
    if (_scheduling) return;
    _timer?.cancel();
    _scheduling = true;
    try {
      _saving = await BackgroundWork.shouldSave();
    } finally {
      _scheduling = false;
    }
    if (!_wanted || _timer != null) return;
    // 指数分布（平均 40 秒、5〜180 秒にしぼる）: 一定の間隔だと、偽装だと見分けられてしまう。
    // 節約するときは平均 160 秒（20〜600 秒）
    final mean = _saving ? 160 : 40;
    final u = 1 - _random.nextDouble();
    final seconds = (-log(u) * mean)
        .clamp(_saving ? 20 : 5, _saving ? 600 : 180)
        .round();
    _timer = Timer(Duration(seconds: seconds), () async {
      _timer = null;
      if (!_wanted) return;
      // 大きさもばらばらに（512B〜16KB 前後。小さめが多い。節約するときは 4KB まで）
      final span = (_saving ? 4 : 16) * 1024;
      final size = 512 + (pow(_random.nextDouble(), 2) * span).round();
      final body = Uint8List(size);
      for (var i = 0; i < size; i++) {
        body[i] = _random.nextInt(256);
      }
      await api.cover(body);
      if (_wanted && await enabled()) unawaited(_schedule());
    });
  }
}

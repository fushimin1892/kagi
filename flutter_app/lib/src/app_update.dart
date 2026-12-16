import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'tls_roots.dart';
import 'tor.dart';
import 'web_blob.dart' show checkWebUpdate, webAppVersion;
import 'lock_guard.dart';

/// この APK を作った時刻（build-apk.ps1 が入れる）。0 は手元で作った版
const int kApkBuild = int.fromEnvironment('KAGI_BUILD');

const _channel = MethodChannel('kagi/security');

enum UpdateOutcome { updating, latest, busy, offline, failed }

class UpdateResult {
  const UpdateResult(this.outcome, this.message);
  final UpdateOutcome outcome;
  final String message;
}

/// 新しい版があるか確かめ、あれば更新する。
/// ブラウザ版（iPhone・PC）は新しい版を覚えてから読み込み直す。
/// Android は新しい APK のダウンロードを開く（入れ直すと更新される）
Future<UpdateResult> checkForUpdate() async {
  if (kIsWeb) {
    final state = await checkWebUpdate();
    switch (state) {
      case 'updating':
        return const UpdateResult(UpdateOutcome.updating, '新しい版があります。更新しています…');
      case 'latest':
        return const UpdateResult(UpdateOutcome.latest, '最新の版です');
      case 'busy':
        return const UpdateResult(
          UpdateOutcome.busy,
          '新しい版があります。動画の送信が終わったら、もう一度押してください',
        );
      case 'offline':
        return const UpdateResult(UpdateOutcome.offline, 'インターネットにつながっていません');
      default:
        return const UpdateResult(
          UpdateOutcome.failed,
          '確かめられませんでした。少し待ってからお試しください',
        );
    }
  }

  if (Platform.isIOS) {
    // 試しの iPhone 版は自分で署名して入れているので、アプリの中からは入れ替えられない
    return const UpdateResult(
      UpdateOutcome.latest,
      'iPhone 版は、パソコンから入れ直すと新しい版になります',
    );
  }
  if (!Platform.isAndroid) {
    return const UpdateResult(UpdateOutcome.latest, 'この端末では更新の確認はありません');
  }
  final ApkRelease release;
  try {
    release = await fetchApkRelease();
  } on _BadRelease {
    return const UpdateResult(
      UpdateOutcome.failed,
      '配布情報の署名を確かめられませんでした（改ざんの疑い）。更新は行いません',
    );
  } catch (_) {
    return const UpdateResult(
      UpdateOutcome.offline,
      '確かめられませんでした。インターネットにつながっているか確認してください',
    );
  }
  if (!release.isNewer) {
    return const UpdateResult(UpdateOutcome.latest, '最新の版です');
  }
  return LockGuard.during(() => installApkRelease(release));
}

/// 署名を確かめた、Android アプリの配布情報
class ApkRelease {
  const ApkRelease({
    required this.build,
    required this.minBuild,
    required this.sha256,
    required this.size,
  });

  final int build;
  final int minBuild;
  final String sha256;
  final int size;

  /// この端末の版より新しいか（手元で作った版 = 0 は、いつも新しいとみなす）
  bool get isNewer => kApkBuild == 0 || build > kApkBuild;

  /// 安全のための更新が出ていて、この端末の版がそれより古いか
  bool get required => kApkBuild != 0 && kApkBuild < minBuild;
}

class _BadRelease implements Exception {}

/// 配布情報（kagi-apk.json）を取り、アプリに埋め込んだ公開鍵で署名を確かめる。
/// サーバーが乗っ取られても、偽の版・偽の SHA-256 は通らない
Future<ApkRelease> fetchApkRelease() async {
  final res = await http
      .get(
        Uri.parse('${api.baseUrl}/kagi-apk.json'),
        headers: {'cache-control': 'no-cache'},
      )
      .timeout(const Duration(seconds: 15));
  if (res.statusCode != 200) throw ApiException(res.statusCode, 'no_info', '');
  final body = jsonDecode(res.body) as Map<String, dynamic>;
  final payload = body['payload'];
  final sig = body['sig'];
  if (payload is! String || sig is! String) throw _BadRelease();
  final ok = await _channel.invokeMethod<bool>('verifyRelease', {
    'payload': payload,
    'sig': sig,
  });
  if (ok != true) throw _BadRelease();
  final p = jsonDecode(payload) as Map<String, dynamic>;
  final sha = p['sha256'];
  if (p['kind'] != 'kagi-apk' ||
      sha is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
    throw _BadRelease();
  }
  return ApkRelease(
    build: (p['build'] as num).toInt(),
    minBuild: (p['minBuild'] as num?)?.toInt() ?? 0,
    sha256: sha,
    size: (p['size'] as num).toInt(),
  );
}

/// 新しい APK をアプリの中でダウンロードし、SHA-256 が配布情報と合えば入れる画面を開く。
/// Android も、入っているアプリと同じ鍵で署名された APK しか上書きを許さない
Future<UpdateResult> installApkRelease(ApkRelease release) async {
  try {
    final step = await _channel.invokeMethod<String>('installApk', {
      // .onion につないでいても、APK はふつうの住所から（Android 側の通信も Tor を通る）
      'url':
          '${api.baseUrl.contains('.onion') ? kagiClearnetBase : api.baseUrl}/kagi.apk',
      'sha256': release.sha256,
      'size': release.size,
      // Tor を使っているときは、ダウンロードも Tor を通す
      'torPort': KagiTor.tunnelPort ?? 0,
    });
    if (step == 'need_permission') {
      return const UpdateResult(
        UpdateOutcome.busy,
        '「この提供元のアプリを許可」をオンにしてから、戻ってもう一度「更新」を押してください',
      );
    }
    return const UpdateResult(
      UpdateOutcome.updating,
      '新しい版を確かめました。表示された画面で「更新」を押してください（データはそのまま残ります）',
    );
  } on PlatformException catch (e) {
    return UpdateResult(UpdateOutcome.failed, '更新できませんでした（${e.message}）');
  }
}

/// 起動したときの自動の確認（Android だけ）。新しい版が無い・確かめられないときは null
Future<ApkRelease?> autoCheckApk() async {
  if (kIsWeb || !Platform.isAndroid || kApkBuild == 0) return null;
  try {
    final r = await fetchApkRelease();
    return r.isNewer ? r : null;
  } catch (_) {
    return null;
  }
}

/// 今動いている版を作った日時（＝直近の更新日時）。設定画面に出して、古い版のままか見分けられるようにする
String appVersionLabel() {
  final ms = kIsWeb ? webAppVersion() : kApkBuild;
  if (ms <= 0) return kIsWeb ? '最終更新: 確かめ中' : '最終更新: 手元で作った版';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '最終更新: ${t.year}/${two(t.month)}/${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

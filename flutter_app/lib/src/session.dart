library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'anon_id.dart';
import 'api.dart';
import 'biometric.dart' as bio;
import 'cover_traffic.dart';
import 'crypto.dart' as c;
import 'device_security.dart';
import 'keep_jobs.dart';
import 'local_prefs.dart';
import 'lock_guard.dart';
import 'media.dart';
import 'secret_chat.dart';
import 'storage.dart';
import 'tls_roots.dart';
import 'tor.dart';
import 'stream_server.dart';
import 'uploads.dart';
import 'web_blob.dart';

enum Stage {
  boot,
  server,
  login,
  register,
  verify,
  recover,
  pinSetup,
  pinEntry,
  ready,
}

const String kFixedServer = String.fromEnvironment(
  'KAGI_SERVER',
  defaultValue: 'https://videoplz.duckdns.org',
);

bool get serverFixed => kFixedServer.isNotEmpty;

const int maxPinFailures = 5;

const Duration _autoLockAfter = Duration(minutes: 2);

// 使っている間に、アカウントが削除されたりログアウトさせられたりしていないかを確かめる間隔
const Duration _sessionWatchEvery = Duration(seconds: 60);

class KagiUser {
  const KagiUser({
    required this.id,
    required this.email,
    required this.emailVerified,
  });

  final String id;
  final String email;
  final bool emailVerified;

  /// サーバーはメールアドレスを持たない（戻せない印だけ）ので、空のときは端末が知っているもの（email）を使う
  factory KagiUser.fromJson(Map<String, dynamic> json, {String email = ''}) =>
      KagiUser(
        id: (json['id'] as String?) ?? '',
        email: ((json['email'] as String?) ?? '').isNotEmpty
            ? json['email'] as String
            : email,
        emailVerified: json['emailVerified'] == true,
      );
}

class _Pending {
  _Pending({
    required this.mode,
    required this.email,
    this.dek,
    this.devVerifyLink,
  });

  final String mode;
  final String email;
  final Uint8List? dek;
  final String? devVerifyLink;
}

class SessionController extends ChangeNotifier with WidgetsBindingObserver {
  SessionController() {
    WidgetsBinding.instance.addObserver(this);
    api.onSessionLost = _onSessionLost;
    unawaited(_loadLockPreference());
    _boot();
  }

  String? _notice;
  bool _signingOut = false;
  Timer? _watch;

  /// ログイン画面に出すお知らせ（削除された・ログアウトさせられた など）
  String? get notice => _notice;

  void clearNotice() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  // サーバーで削除された・ログアウトさせられた・期限が切れたら、鍵を捨ててログイン画面へ戻す
  Future<void> _onSessionLost(ApiException err) async {
    if (_signingOut) return;
    final inUse =
        _stage == Stage.ready ||
        (_stage == Stage.pinEntry && _pending?.mode == 'resume');
    if (!inUse) return;
    final expired = err.code == 'expired';
    _notice = expired ? 'ログインの有効期限が切れました。もう一度ログインしてください。' : 'ログインが無効になりました。アカウントが削除されたか、管理者やほかの端末からログアウトされました。この端末に残っていた鍵と PIN は消しました。';
    // 期限切れ以外は、削除されたアカウントかもしれない。端末に鍵や PIN を残さない
    await _signOutLocal(forgetPin: !expired);
    _setStage(Stage.login);
  }

  Future<void> _checkSession() async {
    if (api.token == null) return;
    try {
      final me = await api.get(
        '/api/auth/me',
        timeout: const Duration(seconds: 15),
      );
      // 動画の速い入り口は、一覧を開き直さなくても戻ってきたときに覚え直す
      if (me.containsKey('mediaUrl')) {
        api.mediaBaseUrl = me['mediaUrl'] as String?;
      }
    } catch (_) {
      // 401 は onSessionLost が処理する。電波が無いだけならそのまま使い続ける
    }
  }

  void _updateWatch() {
    if (_stage == Stage.ready) {
      _watch ??= Timer.periodic(_sessionWatchEvery, (_) => _checkSession());
    } else {
      _watch?.cancel();
      _watch = null;
    }
  }

  Stage _stage = Stage.boot;
  String _server = '';
  KagiUser? _user;
  Uint8List? _dek;
  _Pending? _pending;
  String? _bootError;

  DateTime? _backgroundedAt;

  String? _recoveryCodeToShow;

  Uint8List? _recoveryDek;
  String _recoveryEmail = '';
  String _recoveryAuthKey = '';

  bool _hasRecoveryKey = false;

  // Face ID・指紋でのロック解除（PIN と並べて使える。端末ごと）
  BioRecord? _bio;
  bool _bioSupported = false;
  bool _rootCheckComplete = false;
  bool _checkingRoot = false;
  bool _rootDetected = false;
  bool _rootWarningDismissed = false;
  bool _rootAlertSent = false;
  String? _rootAlertMode;
  String? _rootAlertAccountId;
  DateTime? _rootAlertAttemptAt;

  Stage get stage => _stage;
  String get server => _server;
  KagiUser? get user => _user;
  Uint8List? get dek => _dek;

  /// この端末で Face ID・指紋が使えるか / ロック解除に設定済みか
  bool get bioSupported => _bioSupported;
  bool get bioEnabled => _bio != null;
  String get bioLabel => bio.biometricLabel();
  String? get bootError => _bootError;

  // ---- 組み込みの Tor（Android 版） ----
  String? _bootMessage;
  bool _torFailed = false;
  bool _skipTor = false;

  /// 起動中に出す一言（Tor につないでいる間など）
  String? get bootMessage => _bootMessage;

  /// Tor につながらなかった（もう一度・今回は使わない、を選んでもらう）
  bool get torFailed => _torFailed;

  /// つながらなかったときの診断（画面に出して、写真で送ってもらう）
  String? _torDiagnostics;
  String? get torDiagnostics => _torDiagnostics;

  static const _torAttempts = 3;
  bool _warmingOnion = false;

  /// .onion に直接つながったか
  bool get onOnion => api.baseUrl.contains('.onion');

  // .onion につながったら切り替える（Tor の出口を通らなくなる）。だめなら間をあけて何度か試す。
  // 切り替えは次のやり取りから（送っている途中のものは、そのまま元の経路で終わる）
  Future<void> _warmOnion(String clearnet) async {
    if (_warmingOnion || onOnion || !KagiTor.active) return;
    _warmingOnion = true;
    try {
      const waits = [0, 20, 60];
      for (final wait in waits) {
        if (wait > 0) await Future<void>.delayed(Duration(seconds: wait));
        if (!KagiTor.active || api.baseUrl != clearnet) return;
        try {
          await api.health(
            'https://$kagiOnionHost',
            timeout: const Duration(seconds: 90),
          );
          if (api.baseUrl == clearnet) {
            api.baseUrl = 'https://$kagiOnionHost';
            notifyListeners();
          }
          return;
        } catch (_) {}
      }
    } finally {
      _warmingOnion = false;
    }
  }

  /// Tor を使う設定なのに、つながっていない（「今回は Tor を使わずに」を選んだ後など）
  bool get torMissing => KagiTor.supported && !KagiTor.active;

  // Tor を動かす。つながらなければ自動でやり直し、2 回目からは Snowflake（ブリッジ）を通す
  // （Tor を遮断している回線でもつながる）。ブリッジでつながったら覚えておき、次からは最初から使う
  Future<bool> _startTorWithRetry(void Function(String) say) async {
    var bridges = await KagiTor.bridgesRemembered();
    for (var attempt = 1; attempt <= _torAttempts; attempt++) {
      say(
        bridges
            ? 'Snowflake（ブリッジ）で Tor につないでいます…${attempt > 1 ? '（$attempt 回目）' : ''}'
            : attempt == 1
            ? 'Tor につないでいます…（はじめは 30 秒ほどかかります）'
            : 'Tor につなぎ直しています…（$attempt 回目）',
      );
      try {
        final starting = KagiTor.start(
          timeout: Duration(seconds: bridges ? 120 : 75),
        );
        if (bridges && !KagiTor.usingBridges) {
          try {
            await KagiTor.useBridges();
          } catch (_) {}
        }
        await starting;
        await KagiTor.rememberBridges(KagiTor.usingBridges);
        return true;
      } catch (_) {
        // 直接つながらなければ、次はブリッジで
        bridges = true;
        if (attempt < _torAttempts) {
          await Future<void>.delayed(const Duration(seconds: 3));
        }
      }
    }
    return false;
  }

  /// 使っている途中で Tor につなぎ直す（ログインしたまま。つながれば次のやり取りから Tor を通る）
  Future<bool> connectTorNow() async {
    if (KagiTor.active) return true;
    await _startTorWithRetry((_) {});
    if (!KagiTor.active) return false;
    _skipTor = false;
    notifyListeners();
    final server = _server;
    if (serverFixed && server.isNotEmpty) unawaited(_warmOnion(server));
    return true;
  }

  Future<void> retryTor() async {
    _torFailed = false;
    notifyListeners();
    await _boot();
  }

  /// 今回だけ Tor を使わずにつなぐ（本人が選んだときだけ）
  Future<void> skipTorOnce() async {
    _skipTor = true;
    _torFailed = false;
    notifyListeners();
    await _boot();
  }

  String? get pendingEmail => _pending?.email;

  /// メールなし（ID）で登録した直後か
  bool get pendingAnonymous => _pending?.mode == 'anon';

  /// ログイン画面の ID 欄に、最初から入れておく値（ID で登録した直後）
  String? loginPrefill;
  String? get devVerifyLink => _pending?.devVerifyLink;

  String? get recoveryCodeToShow => _recoveryCodeToShow;

  bool get hasRecoveryKey => _hasRecoveryKey;

  bool get showRootWarning => _rootDetected && !_rootWarningDismissed;

  String get rootWarningMailStatus {
    if (_rootAlertMode == 'dev') return 'dev';
    if (_rootAlertSent) return 'sent';
    if (_rootAlertMode == 'failed') return 'failed';
    return 'pending';
  }

  void dismissRootWarning() {
    _rootWarningDismissed = true;
    notifyListeners();
  }

  bool get recoveryUnlocked => _recoveryDek != null;

  String get recoveryEmail => _recoveryEmail;

  void acknowledgeRecoveryCode() {
    _recoveryCodeToShow = null;
    if (_stage == Stage.recover) {
      _setStage(_pending?.dek != null ? Stage.pinSetup : Stage.login);
      return;
    }
    notifyListeners();
  }

  bool _foreground = true;

  void _syncCover() => unawaited(
    CoverTraffic.instance.update(active: _stage == Stage.ready && _foreground),
  );

  void _setStage(Stage next) {
    _stage = next;
    _updateWatch();
    _syncCover();
    notifyListeners();
    if (next == Stage.ready) unawaited(_checkAndroidRoot());
    if (next == Stage.ready || next == Stage.pinEntry) unawaited(refreshBio());
  }

  /// Face ID・指紋の設定を読み直す（ロック解除の画面で、ボタンを押した瞬間に呼べるよう先に読んでおく）
  Future<void> refreshBio() async {
    try {
      final supported = await bio.biometricSupported();
      final record = supported ? await KagiStorage.getBio() : null;
      if (supported == _bioSupported &&
          record?.wrapped.ct == _bio?.wrapped.ct) {
        return;
      }
      _bioSupported = supported;
      _bio = record;
      notifyListeners();
    } catch (_) {}
  }

  /// Face ID・指紋でのロック解除を設定する（ロック解除済みのときだけ）。
  /// 端末の中だけで取り出せる 32 バイトの秘密でデータの鍵を包み、端末に置く。サーバーには何も送らない
  Future<void> enableBio() async {
    final target = _dek;
    if (target == null) throw ApiException(0, 'no_key', '先にロックを解除してください');
    final enrolled = await LockGuard.during(
      () => bio.biometricEnroll(c.randomBytes(32)),
    );
    final secret =
        enrolled.secret ??
        await LockGuard.during<Uint8List>(
          () => bio.biometricSecret(
            credentialId: enrolled.credentialId,
            salt: enrolled.salt,
            sealedSecret: enrolled.sealedSecret,
          ),
        );
    final record = BioRecord(
      credentialId: enrolled.credentialId,
      salt: enrolled.salt,
      sealedSecret: enrolled.sealedSecret,
      wrapped: await c.seal(secret, target),
      userId: _user?.id ?? '',
      keyCheck: await c.keyCheck(target),
    );
    await KagiStorage.setBio(record);
    _bio = record;
    notifyListeners();
  }

  /// Face ID・指紋でのロック解除をやめる（PIN はそのまま使える）
  Future<void> disableBio() async {
    await KagiStorage.setBio(null);
    _bio = null;
    notifyListeners();
  }

  /// Face ID・指紋でロックを解除する（PIN と同じく、端末に置いたデータの鍵を開く）
  Future<void> unlockWithBio() async {
    final record = _bio ?? await KagiStorage.getBio();
    if (record == null) {
      throw ApiException(
        0,
        'no_bio',
        '${bio.biometricLabel()} は設定されていません。PIN で解除してください。',
      );
    }
    final secret = await LockGuard.during(
      () => bio.biometricSecret(
        credentialId: record.credentialId,
        salt: record.salt,
        sealedSecret: record.sealedSecret,
      ),
    );
    Uint8List unwrapped;
    try {
      unwrapped = await c.open(secret, record.wrapped);
    } catch (_) {
      await disableBio();
      throw ApiException(
        0,
        'bio_broken',
        '${bio.biometricLabel()} の設定が使えなくなりました。PIN で解除してから設定し直してください。',
      );
    }
    final pending = _pending;
    if (pending != null &&
        pending.mode == 'verify' &&
        pending.dek != null &&
        !c.bytesEqual(unwrapped, pending.dek!)) {
      await disableBio();
      throw ApiException(
        0,
        'bio_mismatch',
        'この端末の ${bio.biometricLabel()} は別のアカウント用でした。PIN で解除してください。',
      );
    }
    await _completeUnlock(unwrapped);
  }

  Future<void> _checkAndroidRoot() async {
    if (_stage != Stage.ready || _checkingRoot) return;
    if (_rootCheckComplete && !_rootDetected) return;
    final accountId = _user?.id ?? '';
    if (_rootDetected &&
        _rootAlertAccountId == accountId &&
        _rootAlertMode != 'failed') {
      return;
    }
    final lastAttempt = _rootAlertAttemptAt;
    if (_rootDetected &&
        lastAttempt != null &&
        DateTime.now().difference(lastAttempt) < const Duration(minutes: 10)) {
      return;
    }

    _checkingRoot = true;
    try {
      if (!_rootCheckComplete) {
        final indicators = await androidRootIndicators();
        _rootCheckComplete = true;
        if (indicators.isEmpty) return;
        _rootDetected = true;
        _rootWarningDismissed = false;
        notifyListeners();
      }

      _rootAlertAttemptAt = DateTime.now();
      try {
        final response = await api.post('/api/security/device-warning', {
          'event': 'root_suspected',
        }, timeout: const Duration(seconds: 25));
        _rootAlertSent =
            response['notified'] == true || response['alreadyNotified'] == true;
        _rootAlertMode =
            response['mailMode'] as String? ??
            (response['queued'] == true ? 'dev' : null);
        if (_rootAlertSent || response['queued'] == true) {
          _rootAlertAccountId = accountId;
        }
      } catch (_) {
        _rootAlertMode = 'failed';
      }
      notifyListeners();
    } finally {
      _checkingRoot = false;
    }
  }

  Future<void> _boot() async {
    try {
      await KagiStorage.init();
      KagiStorage.clearMedia();
      var saved = await KagiStorage.getServer();
      if (serverFixed) {
        final target = kIsWeb ? Uri.base.origin : kFixedServer;
        if (saved != null && saved.isNotEmpty && saved != target) {
          await KagiStorage.setSession(null);
          await KagiStorage.setPin(null);
          KagiStorage.clearCache();
          KagiStorage.clearCipher();
        }
        await KagiStorage.setServer(target);
        saved = target;
      }
      if ((saved == null || saved.isEmpty) && kIsWeb) {
        final origin = Uri.base.origin;
        try {
          await api.health(origin);
          await KagiStorage.setServer(origin);
          saved = origin;
        } catch (_) {}
      }
      if (saved == null || saved.isEmpty) {
        _setStage(Stage.server);
        return;
      }
      // Android 版は、通信を始める前に Tor を動かす。つながるまでは、どこにも接続しない
      if (!_skipTor && !KagiTor.active && await KagiTor.enabled()) {
        final started = await _startTorWithRetry((message) {
          _bootMessage = message;
          notifyListeners();
        });
        _bootMessage = null;
        if (!started) {
          _torDiagnostics = await KagiTor.diagnostics();
          _torFailed = true;
          notifyListeners();
          return;
        }
      }
      // まずは、ふつうの住所へ Tor 経由ですぐつなぐ（IP アドレスは隠れたまま）。
      // .onion への道筋づくりは最初の 1 回が 15〜60 秒かかるので、裏で済ませて、できたら切り替える
      api.baseUrl = saved;
      _server = saved;
      if (KagiTor.active && serverFixed) unawaited(_warmOnion(saved));

      final session = await KagiStorage.getSession();
      final pin = await KagiStorage.getPin();

      if (session != null && pin != null) {
        api.token = session.token;
        _user = KagiUser(id: '', email: session.email, emailVerified: true);
        _pending = _Pending(mode: 'resume', email: session.email);
        _setStage(Stage.pinEntry);
        // PIN を聞く前に、削除されていないか確かめる（無効ならログイン画面へ）
        unawaited(_checkSession());
      } else {
        if (session != null) await KagiStorage.setSession(null);
        _setStage(Stage.login);
      }
    } catch (err) {
      _bootError = '$err';
      _setStage(serverFixed ? Stage.login : Stage.server);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncCover();
    if (state == AppLifecycleState.resumed) {
      final since = _backgroundedAt;
      _backgroundedAt = null;
      if (since != null &&
          DateTime.now().difference(since) > _autoLockAfter &&
          _stage == Stage.ready) {
        lock();
      }
      if (_stage == Stage.ready ||
          (_stage == Stage.pinEntry && _pending?.mode == 'resume')) {
        unawaited(_checkSession());
      }
      if (_stage == Stage.ready) unawaited(_checkAndroidRoot());
      // まだ .onion に切り替わっていなければ、戻ってきたときにもう一度試す
      final server = _server;
      if (KagiTor.active && serverFixed && server.isNotEmpty && !onOnion) {
        unawaited(_warmOnion(server));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _backgroundedAt = DateTime.now();
      // 「アプリを離れたらすぐロック」: ほかのアプリに移った（裏に回った）瞬間に鍵をメモリから消す。
      // 通知を下ろしただけ（inactive）や、Kagi 自身が開いた画面（動画を選ぶ・Face ID など）ではロックしない
      if (state == AppLifecycleState.paused &&
          _lockImmediately &&
          _stage == Stage.ready &&
          !LockGuard.active) {
        lock();
      }
    }
  }

  static const _lockNowKey = 'kagi.lock.immediate';
  bool _lockImmediately = false;

  /// アプリを離れたらすぐロックするか（オフなら、裏に回して 2 分たつとロック）
  bool get lockImmediately => _lockImmediately;

  Future<void> setLockImmediately(bool on) async {
    _lockImmediately = on;
    notifyListeners();
    await writeLocalPref(_lockNowKey, on ? '1' : null);
  }

  Future<void> _loadLockPreference() async {
    try {
      _lockImmediately = (await readLocalPref(_lockNowKey)) == '1';
    } catch (_) {}
  }

  void lock() {
    _dek = null;
    SecretVault.instance.close();
    _clearRecoveryState();
    _recoveryCodeToShow = null;
    // 送信中の動画は、ロックしても送り続ける（裏に回して 2 分たつと自動でロックされるため、
    // ここで止めると長い動画が送れない）。送信は自分の鍵の写しで暗号化を続け、画面には何も出さない。
    // ログアウトや端末の鍵の消去では、これまでどおり止める
    if (!UploadQueue.instance.busy) UploadQueue.instance.reset();
    MediaStreamServer.shutdown();
    stopAllSwStreams();
    KagiStorage.clearMedia();
    _pending = _Pending(mode: 'resume', email: _user?.email ?? '');
    _setStage(Stage.pinEntry);
  }

  Future<String> connectServer(String input) async {
    final url = KagiApi.normalizeServerUrl(input);
    if (url == null) {
      throw ApiException(0, 'bad_url', 'アドレスの形式が正しくありません');
    }
    await api.health(url);
    await KagiStorage.setServer(url);
    api.baseUrl = url;
    _server = url;
    _bootError = null;
    _setStage(Stage.login);
    return url;
  }

  Future<void> changeServer() async {
    if (serverFixed) return;
    await _signOutLocal(forgetPin: true);
    await KagiStorage.setServer(null);
    _setStage(Stage.server);
  }

  Future<void> register({
    required String email,
    required String password,
    bool anonymous = false,
  }) async {
    _notice = null;
    const kdf = c.KdfParams.current;
    final keys = await c.deriveAccountKeys(email, password, kdf);
    final freshDek = c.randomBytes(32);
    final wrapped = await c.seal(keys.masterKey, freshDek);

    final code = c.generateRecoveryCode();
    final recovery = await c.deriveRecoveryKeys(email, code);
    final recoveryWrapped = await c.seal(recovery.wrapKey, freshDek);

    final res = await api.post(
      '/api/auth/register',
      {
        'email': email,
        'authKey': keys.authKey,
        'wrappedDek': wrapped.toJson(),
        'kdf': kdf.toJson(),
        'recoveryAuthKey': recovery.authKey,
        'recoveryWrappedDek': recoveryWrapped.toJson(),
        'recoveryKdf': {'version': 1, 'iterations': c.recoveryIterations},
      },
      auth: false,
      timeout: const Duration(seconds: 45),
    );

    _recoveryCodeToShow = c.formatRecoveryCode(code);
    _hasRecoveryKey = true;
    _pending = _Pending(
      mode: anonymous || res['anonymous'] == true ? 'anon' : 'verify-mail',
      email: email,
      devVerifyLink: res['devVerifyLink'] as String?,
    );
    _setStage(Stage.verify);
  }

  Future<Map<String, dynamic>> resendVerification(String email) async {
    final res = await api.post(
      '/api/auth/resend',
      {'email': email},
      auth: false,
      timeout: const Duration(seconds: 45),
    );
    final link = res['devVerifyLink'] as String?;
    if (link != null && _pending != null) {
      _pending = _Pending(
        mode: _pending!.mode,
        email: _pending!.email,
        devVerifyLink: link,
      );
      notifyListeners();
    }
    return res;
  }

  Future<void> login({
    required String email,
    required String password,
    required bool remember,
  }) async {
    // ID（メールなしのアカウント）は、区切りや大文字を取り除いてから使う
    email = normalizeAccountName(email);
    final kdf = await _kdfOf(email);
    final keys = await c.deriveAccountKeys(email, password, kdf);

    final res = await api.post(
      '/api/auth/login',
      {
        'email': email,
        'authKey': keys.authKey,
        'remember': remember,
        // ログイン中の端末の一覧に出す、大まかな種類だけ（機種名などは送らない）
        'device': kIsWeb
            ? 'web'
            : (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android'),
      },
      auth: false,
      timeout: const Duration(seconds: 45),
    );

    Uint8List unlocked;
    try {
      unlocked = await c.open(
        keys.masterKey,
        c.Sealed.fromJson((res['wrappedDek'] as Map).cast<String, dynamic>()),
      );
    } catch (_) {
      throw ApiException(0, 'bad_key', '鍵を取り出せませんでした。パスワードをご確認ください。');
    }

    final user = KagiUser.fromJson(
      (res['user'] as Map).cast<String, dynamic>(),
      email: email,
    );
    api.token = res['token'] as String;
    _user = user;
    _hasRecoveryKey = res['hasRecoveryKey'] == true;
    if (!kdf.isCurrent) {
      // 前のやり方（PBKDF2）のアカウントは、ログインできたこの機会に Argon2id へ移す。
      // 失敗しても次のログインでまた試すだけなので、ログインは止めない
      unawaited(
        _upgradeKdf(email, password, keys.authKey, unlocked).catchError((_) {}),
      );
    }

    if (remember) {
      await KagiStorage.setSession(
        StoredSession(
          token: res['token'] as String,
          email: user.email,
          expiresAt: (res['expiresAt'] as num?)?.toInt() ?? 0,
        ),
      );
    } else {
      await KagiStorage.setSession(null);
    }

    // メールアドレスでは見分けない（消したアカウントと同じアドレスで作り直すことがあるため）。
    // 鍵から作った印とユーザー ID が両方一致したときだけ、この端末の PIN を使う。
    // 印の無い古い形式の PIN は、メールアドレスが残っているので捨てて登録し直してもらう
    final pin = await KagiStorage.getPin();
    final check = await c.keyCheck(unlocked);
    final sameAccount =
        pin != null &&
        pin.keyCheck.isNotEmpty &&
        pin.keyCheck == check &&
        user.id.isNotEmpty &&
        pin.userId == user.id;

    if (sameAccount) {
      _pending = _Pending(mode: 'verify', email: user.email, dek: unlocked);
      _setStage(Stage.pinEntry);
    } else {
      if (pin != null) await KagiStorage.setPin(null);
      _pending = _Pending(mode: 'setup', email: user.email, dek: unlocked);
      _setStage(Stage.pinSetup);
    }
  }

  /// PIN を決め直してもらうときの一言（以前の 4〜5 桁や、以前の鍵の作り方の PIN）
  String? _pinNotice;
  String? get pinNotice => _pinNotice;

  /// PIN の鍵。新しい形は Argon2id、以前の形は PBKDF2
  Future<Uint8List> _pinKeyFor(PinRecord record, String pin) =>
      record.kdf == 'argon2id'
      ? c.derivePinKeyArgon(
          pin,
          c.fromBase64(record.salt),
          memoryKiB: record.memoryKiB,
          iterations: record.iterations,
        )
      : c.derivePinKey(pin, c.fromBase64(record.salt), record.iterations);

  Future<void> setupPin(String pin) async {
    final target = _pending?.dek;
    if (target == null) throw ApiException(0, 'no_key', '先にログインしてください');
    // 新しく決める PIN は 6〜8 桁（widgets/pin_pad.dart の pinMin・pinMax）
    if (!RegExp(r'^\d{6,8}$').hasMatch(pin)) {
      throw ApiException(0, 'short_pin', 'PIN は 6〜8 桁にしてください');
    }

    final salt = c.randomBytes(16);
    final key = await c.derivePinKeyArgon(pin, salt);
    final wrapped = await c.seal(key, target);

    await KagiStorage.setPin(
      PinRecord(
        email: '',
        salt: c.toBase64(salt),
        iterations: c.pinArgonIterations,
        wrapped: wrapped,
        failures: 0,
        userId: _user?.id ?? '',
        keyCheck: await c.keyCheck(target),
        kdf: 'argon2id',
        memoryKiB: c.pinArgonMemoryKiB,
      ),
    );

    _dek = target;
    _pending = null;
    _pinNotice = null;
    _setStage(Stage.ready);
    _expireSecretIfIdle();
  }

  // PIN を打っている間に、その時点の数字で鍵の計算を先に始めておく。
  // 「入る」を押したときには答えが出ているので、合っていても間違っていてもすぐ分かる
  String? _warmPin;
  Future<Uint8List>? _warmKey;

  Timer? _warmTimer;

  /// 打つ手が止まったら（0.25 秒）、そこまでの数字で鍵の計算を始めておく。
  /// 新しい形（Argon2id）は重いので、打つたびには計算しない
  Future<void> prewarmPin(String pin) async {
    _warmTimer?.cancel();
    if (pin.length < 4) {
      _warmPin = null;
      _warmKey = null;
      return;
    }
    _warmTimer = Timer(const Duration(milliseconds: 250), () async {
      final record = await KagiStorage.getPin();
      if (record == null) return;
      final key = _pinKeyFor(record, pin);
      key.ignore();
      _warmPin = pin;
      _warmKey = key;
    });
  }

  Future<void> unlockWithPin(String pin) async {
    final record = await KagiStorage.getPin();
    if (record == null) {
      _setStage(Stage.login);
      throw ApiException(0, 'no_pin', 'この端末に PIN が登録されていません。パスワードでログインしてください。');
    }

    final warm = _warmPin == pin ? _warmKey : null;
    _warmPin = null;
    _warmKey = null;
    final key = await (warm ?? _pinKeyFor(record, pin));
    Uint8List unwrapped;
    try {
      unwrapped = await c.open(key, record.wrapped);
    } catch (_) {
      final failures = await KagiStorage.bumpPinFailure();
      if (failures >= maxPinFailures) {
        final wiped = _user?.id ?? record.userId;
        if (wiped.isNotEmpty) await SecretVault.wipe(wiped);
        api.token = null;
        _dek = null;
        _user = null;
        _pending = null;
        _clearRecoveryState();
        _recoveryCodeToShow = null;
        _hasRecoveryKey = false;
        UploadQueue.instance.reset();
        _setStage(Stage.login);
        await MediaStreamServer.shutdown();
        await stopAllSwStreams();
        await Media.clearDeviceCache();
        await KagiStorage.wipeDevice();
        throw ApiException(
          0,
          'pin_wiped',
          'PIN を $maxPinFailures 回まちがえたため、この端末の鍵を消去しました。パスワードでログインし直してください。',
        );
      }
      throw ApiException(
        0,
        'bad_pin',
        'PIN が違います（あと ${maxPinFailures - failures} 回）',
      );
    }
    await KagiStorage.resetPinFailures();

    final pending = _pending;
    if (pending != null && pending.mode == 'verify' && pending.dek != null) {
      if (!c.bytesEqual(unwrapped, pending.dek!)) {
        await KagiStorage.setPin(null);
        _setStage(Stage.pinSetup);
        throw ApiException(
          0,
          'pin_mismatch',
          'この端末の PIN は別のアカウント用でした。PIN を登録し直してください。',
        );
      }
    }
    await _completeUnlock(unwrapped, migratePin: true);
    // 以前の 4〜5 桁の PIN や、以前の鍵の作り方の PIN なら、開いたあとで 6 桁以上に決め直してもらう
    if (_stage == Stage.ready && (record.kdf != 'argon2id' || pin.length < 6)) {
      _pending = _Pending(
        mode: 'upgrade-pin',
        email: _user?.email ?? '',
        dek: _dek,
      );
      _pinNotice = 'PIN を決め直してください（6〜8 桁）';
      _setStage(Stage.pinSetup);
    }
  }

  /// PIN でも Face ID・指紋でも、データの鍵を開けたあとは同じ流れでロックを解く
  Future<void> _completeUnlock(
    Uint8List unwrapped, {
    bool migratePin = false,
  }) async {
    final pending = _pending;
    if (pending != null && pending.mode == 'resume') {
      try {
        final me = await api.get(
          '/api/auth/me',
          timeout: const Duration(seconds: 15),
        );
        _user = KagiUser.fromJson(
          (me['user'] as Map).cast<String, dynamic>(),
          email: _user?.email ?? pending.email,
        );
        _hasRecoveryKey = me['hasRecoveryKey'] == true;
        if (me.containsKey('mediaUrl')) {
          api.mediaBaseUrl = me['mediaUrl'] as String?;
        }
      } on ApiException catch (err) {
        if (err.status == 401 || err.status == 403) {
          // 端末の後片付け（PIN や鍵を消すか）は onSessionLost が理由に合わせて行う
          await KagiStorage.setSession(null);
          api.token = null;
          _pending = null;
          _setStage(Stage.login);
          throw ApiException(
            0,
            'session_lost',
            _notice ?? 'ログインが無効になりました。パスワードでログインしてください。',
          );
        }
      }
    }

    // 古い形式の PIN（メールアドレス入り・印なし）は、ここで新しい形式に書き換える
    final current = migratePin ? await KagiStorage.getPin() : null;
    final userId = _user?.id ?? '';
    if (current != null &&
        userId.isNotEmpty &&
        (current.email.isNotEmpty ||
            current.keyCheck.isEmpty ||
            current.userId.isEmpty)) {
      await KagiStorage.setPin(
        PinRecord(
          email: '',
          salt: current.salt,
          iterations: current.iterations,
          wrapped: current.wrapped,
          failures: 0,
          userId: userId,
          keyCheck: await c.keyCheck(unwrapped),
          kdf: current.kdf,
          memoryKiB: current.memoryKiB,
        ),
      );
    }

    _dek = unwrapped;
    _pending = null;
    _setStage(Stage.ready);
    _expireSecretIfIdle();
  }

  /// シークレットチャットを 10 時間使っていなければ、ロックを解いた時点ですべて消す
  void _expireSecretIfIdle() {
    final id = _user?.id;
    final dek = _dek;
    if (id == null || id.isEmpty || dek == null) return;
    unawaited(SecretVault.expireIfIdle(id, dek).catchError((_) {}));
  }

  Future<void> _signOutLocal({required bool forgetPin}) async {
    _signingOut = true;
    try {
      final signedOut = _user?.id;
      if (signedOut != null) await SecretVault.wipe(signedOut);
      _clearRecoveryState();
      _recoveryCodeToShow = null;
      _hasRecoveryKey = false;
      _dek = null;
      _user = null;
      _pending = null;
      _watch?.cancel();
      _watch = null;
      await MediaStreamServer.shutdown();
      await stopAllSwStreams();
      UploadQueue.instance.reset();
      KeepJobs.cancelAll();
      await Media.clearDeviceCache();
      try {
        await api.post(
          '/api/auth/logout',
          {},
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {}
      api.token = null;
      await KagiStorage.setSession(null);
      if (forgetPin) {
        await KagiStorage.setPin(null);
        KagiStorage.clearCipher();
      }
      KagiStorage.clearCache();
      KagiStorage.clearMedia();
    } finally {
      _signingOut = false;
    }
  }

  Future<void> logout({bool forgetPin = false}) async {
    await _signOutLocal(forgetPin: forgetPin);
    _setStage(Stage.login);
  }

  Future<void> deleteAccount(String password) async {
    final current = _user;
    if (current == null) throw ApiException(0, 'no_user', 'ログインしていません');
    final keys = await c.deriveAccountKeys(
      current.email,
      password,
      await _kdfOf(current.email),
    );
    await api.post('/api/auth/delete-account', {
      'authKey': keys.authKey,
    }, timeout: const Duration(seconds: 45));
    await _signOutLocal(forgetPin: true);
    _notice = 'アカウントを削除しました。この端末に残っていた鍵と PIN も消しました。';
    _setStage(Stage.login);
  }

  Future<void> changePassword({
    required String current,
    required String next,
  }) async {
    final user = _user;
    final key = _dek;
    if (user == null || key == null) {
      throw ApiException(0, 'no_user', 'ログインしていません');
    }
    final currentKeys = await c.deriveAccountKeys(
      user.email,
      current,
      await _kdfOf(user.email),
    );
    const kdf = c.KdfParams.current;
    final nextKeys = await c.deriveAccountKeys(user.email, next, kdf);
    final rewrapped = await c.seal(nextKeys.masterKey, key);

    final res = await api.post('/api/auth/password', {
      'currentAuthKey': currentKeys.authKey,
      'newAuthKey': nextKeys.authKey,
      'wrappedDek': rewrapped.toJson(),
      'kdf': kdf.toJson(),
    }, timeout: const Duration(seconds: 45));

    api.token = res['token'] as String;
    final session = await KagiStorage.getSession();
    if (session != null) {
      await KagiStorage.setSession(
        StoredSession(
          token: res['token'] as String,
          email: session.email,
          expiresAt: (res['expiresAt'] as num?)?.toInt() ?? session.expiresAt,
        ),
      );
    }
  }

  void _clearRecoveryState() {
    _recoveryDek = null;
    _recoveryEmail = '';
    _recoveryAuthKey = '';
  }

  Future<String> _currentAuthKey(String email, String password) async {
    final keys = await c.deriveAccountKeys(
      email,
      password,
      await _kdfOf(email),
    );
    return keys.authKey;
  }

  /// そのアカウントがパスワードから鍵を作るやり方（サーバーに聞く）
  Future<c.KdfParams> _kdfOf(String email) async {
    final params = await api.post('/api/auth/params', {
      'email': email,
    }, auth: false);
    return c.KdfParams.fromServer(params);
  }

  /// 前のやり方（PBKDF2）の鍵を、同じパスワードのまま Argon2id で作り直す
  Future<void> _upgradeKdf(
    String email,
    String password,
    String oldAuthKey,
    Uint8List dek,
  ) async {
    const kdf = c.KdfParams.current;
    final next = await c.deriveAccountKeys(email, password, kdf);
    final wrapped = await c.seal(next.masterKey, dek);
    await api.post('/api/auth/upgrade-kdf', {
      'currentAuthKey': oldAuthKey,
      'newAuthKey': next.authKey,
      'wrappedDek': wrapped.toJson(),
      'kdf': kdf.toJson(),
    }, timeout: const Duration(seconds: 45));
  }

  Future<void> regenerateRecoveryKey(String password) async {
    final user = _user;
    final key = _dek;
    if (user == null || key == null) {
      throw ApiException(0, 'no_user', 'ログインしていません');
    }
    final authKey = await _currentAuthKey(user.email, password);
    final code = c.generateRecoveryCode();
    final recovery = await c.deriveRecoveryKeys(user.email, code);
    final wrapped = await c.seal(recovery.wrapKey, key);

    await api.post('/api/auth/recovery/set', {
      'authKey': authKey,
      'recoveryAuthKey': recovery.authKey,
      'recoveryWrappedDek': wrapped.toJson(),
      'recoveryKdf': {'version': 1, 'iterations': c.recoveryIterations},
    }, timeout: const Duration(seconds: 45));

    _hasRecoveryKey = true;
    _recoveryCodeToShow = c.formatRecoveryCode(code);
    notifyListeners();
  }

  Future<void> removeRecoveryKey(String password) async {
    final user = _user;
    if (user == null) throw ApiException(0, 'no_user', 'ログインしていません');
    final authKey = await _currentAuthKey(user.email, password);
    await api.post('/api/auth/recovery/remove', {
      'authKey': authKey,
    }, timeout: const Duration(seconds: 45));
    _hasRecoveryKey = false;
    _recoveryCodeToShow = null;
    notifyListeners();
  }

  Future<void> startRecovery({
    required String email,
    required String code,
  }) async {
    if (!c.looksLikeRecoveryCode(code)) {
      throw ApiException(
        0,
        'bad_recovery_key',
        '回復キーは 32 文字です。控えを見ながらもう一度入力してください。',
      );
    }
    final trimmed = normalizeAccountName(email);
    final probe = await c.deriveRecoveryKeys(trimmed, code);

    final res = await api.post(
      '/api/auth/recovery/begin',
      {'email': trimmed, 'recoveryAuthKey': probe.authKey},
      auth: false,
      timeout: const Duration(seconds: 45),
    );

    final iterations =
        (res['recoveryKdf'] as Map?)?['iterations'] as num? ??
        c.recoveryIterations;
    final keys = iterations.toInt() == c.recoveryIterations
        ? probe
        : await c.deriveRecoveryKeys(trimmed, code, iterations.toInt());

    Uint8List unlocked;
    try {
      unlocked = await c.open(
        keys.wrapKey,
        c.Sealed.fromJson(
          (res['recoveryWrappedDek'] as Map).cast<String, dynamic>(),
        ),
      );
    } catch (_) {
      throw ApiException(0, 'bad_key', '鍵を取り出せませんでした。回復キーをご確認ください。');
    }

    _recoveryDek = unlocked;
    _recoveryEmail = (res['email'] as String?) ?? trimmed;
    _recoveryAuthKey = keys.authKey;
    notifyListeners();
  }

  Future<void> finishRecovery(String newPassword) async {
    final key = _recoveryDek;
    final email = _recoveryEmail;
    if (key == null || email.isEmpty) {
      throw ApiException(0, 'no_recovery', '先に回復キーを確認してください');
    }

    const kdf = c.KdfParams.current;
    final keys = await c.deriveAccountKeys(email, newPassword, kdf);
    final wrapped = await c.seal(keys.masterKey, key);

    final code = c.generateRecoveryCode();
    final recovery = await c.deriveRecoveryKeys(email, code);
    final recoveryWrapped = await c.seal(recovery.wrapKey, key);

    final res = await api.post(
      '/api/auth/recovery/finish',
      {
        'email': email,
        'recoveryAuthKey': _recoveryAuthKey,
        'newAuthKey': keys.authKey,
        'wrappedDek': wrapped.toJson(),
        'kdf': kdf.toJson(),
        'recoveryWrappedDek': recoveryWrapped.toJson(),
        'newRecoveryAuthKey': recovery.authKey,
        'recoveryKdf': {'version': 1, 'iterations': c.recoveryIterations},
      },
      auth: false,
      timeout: const Duration(seconds: 45),
    );

    final user = KagiUser.fromJson(
      (res['user'] as Map).cast<String, dynamic>(),
      email: email,
    );
    api.token = res['token'] as String;
    _user = user;
    _hasRecoveryKey = true;
    _recoveryCodeToShow = c.formatRecoveryCode(code);

    await KagiStorage.setSession(null);
    await KagiStorage.setPin(null);

    final dek = key;
    _clearRecoveryState();
    _pending = _Pending(mode: 'setup', email: user.email, dek: dek);
    notifyListeners();
  }

  void cancelRecovery() {
    _clearRecoveryState();
    _setStage(Stage.login);
  }

  void goto(Stage next) => _setStage(next);

  bool _disposed = false;

  // 起動の処理（Tor の起動など）は時間がかかるので、終わる前に閉じられても知らせを送らない
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _watch?.cancel();
    if (api.onSessionLost == _onSessionLost) api.onSessionLost = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class SessionScope extends InheritedNotifier<SessionController> {
  const SessionScope({
    super.key,
    required SessionController super.notifier,
    required super.child,
  });

  static SessionController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SessionScope>();
    assert(scope?.notifier != null, 'SessionScope の外で of() が呼ばれました');
    return scope!.notifier!;
  }
}

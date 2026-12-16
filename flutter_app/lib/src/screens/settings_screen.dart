library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../anon_id.dart';
import '../api.dart';
import '../app_update.dart';
import '../data.dart';
import '../format.dart';
import '../media.dart';
import '../cover_traffic.dart';
import '../session.dart';
import '../theme.dart';
import '../tor.dart';
import '../widgets/appearance_selector.dart';
import '../widgets/avatar.dart';
import '../widgets/onion_hint.dart';
import '../widgets/ui.dart';
import 'change_password_screen.dart';
import 'recovery_key_screen.dart';
import 'sessions_screen.dart';
import 'shares_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _usage;
  final _deletePassword = TextEditingController();
  bool _showDelete = false;
  bool _deleting = false;
  String? _error;
  bool _started = false;

  String _usageFor = '';
  bool _clearing = false;
  bool _checkingUpdate = false;
  String? _updateNote;
  bool _bioBusy = false;
  String? _bioNote;

  AvatarChoice _avatar = const AvatarChoice();

  String? _avatarFor;

  // Face ID・指紋でのロック解除のオン・オフ。ブラウザは押した直後でないと Face ID を出さないので、すぐ呼ぶ
  Future<void> _toggleBio(SessionController session) async {
    if (_bioBusy) return;
    final turningOn = !session.bioEnabled;
    final work = turningOn ? session.enableBio() : session.disableBio();
    setState(() {
      _bioBusy = true;
      _bioNote = null;
    });
    try {
      await work;
      _bioNote = turningOn
          ? '次から ${session.bioLabel} でロックを解除できます（PIN も使えます）'
          : '${session.bioLabel} でのロック解除をやめました（PIN で解除できます）';
    } catch (err) {
      _bioNote = '$err';
    }
    if (mounted) setState(() => _bioBusy = false);
  }

  // サーバーから見えている自分の IP アドレス。押したときだけ聞き、画面に出すだけで端末にも残さない
  bool _checkingNet = false;
  String? _netNote;

  /// Android 版: Tor を使うかどうか（次に開いたときから）
  // ブラウザ版: Tor Browser で .onion を開く案内
  Future<void> _showOnionHint() => showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: KagiColors.of(ctx).panel,
      content: const SingleChildScrollView(child: OnionHint()),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('閉じる'),
        ),
      ],
    ),
  );

  bool _connectingTor = false;
  bool torWanted = false;
  bool _cover = true;

  Future<void> _toggleCover() async {
    final next = !_cover;
    await CoverTraffic.setEnabled(next);
    if (mounted) setState(() => _cover = next);
  }

  // Tor を使う設定なのに、つながっていないとき: つなぎ直す（または使わない設定にする）
  Future<void> _reconnectTor() async {
    final c = KagiColors.of(context);
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.panel,
        title: const Text('Tor につながっていません'),
        content: const Text(
          'いまは通常のインターネットでつないでいるため、サーバーと回線業者にこの端末の IP アドレスが伝わっています。\n\nTor につなぎ直しますか？（ログインしたまま切り替わります）',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'off'),
            child: const Text('Tor を使わない設定にする'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'connect'),
            child: const Text('つなぎ直す'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'off') {
      await KagiTor.setEnabled(false);
      if (mounted) setState(() => _netNote = '次に開いたときから、Tor を使いません');
      return;
    }
    setState(() {
      _connectingTor = true;
      _netNote = null;
    });
    final ok = await SessionScope.of(context).connectTorNow();
    if (!mounted) return;
    setState(() {
      _connectingTor = false;
      _netNote = ok
          ? 'Tor につながりました（IP アドレスは隠れています）'
          : 'Tor につながりませんでした。電波の良い所で、もう一度お試しください';
    });
  }

  Future<void> _toggleTor() async {
    final on = await KagiTor.enabled();
    if (!mounted) return;
    if (on && !KagiTor.active) return _reconnectTor();
    final c = KagiColors.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.panel,
        title: Text(on ? 'Tor を使わないようにしますか？' : 'Tor を使いますか？'),
        content: Text(
          on
              ? '次に開いたときから、ふつうのインターネットでつなぎます。\n\nサーバーと回線業者に、この端末の IP アドレスが伝わります。'
              : '次に開いたときから、通信をすべて Tor 経由にします。\n\nIP アドレスはサーバーにも回線業者にも伝わりません（動画は遅くなります）。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(on ? '使わない' : '使う'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await KagiTor.setEnabled(!on);
    if (mounted) {
      setState(
        () => _netNote = on ? '次に開いたときから、Tor を使いません' : '次に開いたときから、Tor を使います',
      );
    }
  }

  Future<void> _checkNet() async {
    setState(() => _checkingNet = true);
    try {
      final res = await api.get(
        '/api/net/me',
        timeout: const Duration(seconds: 20),
      );
      final ip = res['ip'] as String?;
      final country = (res['country'] as Map?)?['name'] as String?;
      _netNote = res['via'] == 'tor'
          ? 'Tor を通っているので、サーバーにもあなたの IP アドレスと国は届いていません'
          : (ip == null || ip.isEmpty
                ? '分かりませんでした'
                : 'IP: $ip\n国: ${country ?? '分かりませんでした'}');
    } catch (err) {
      _netNote = '確かめられませんでした（$err）';
    } finally {
      if (mounted) setState(() => _checkingNet = false);
    }
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _checkingUpdate = true;
      _updateNote = null;
    });
    final result = await checkForUpdate();
    if (!mounted) return;
    setState(() {
      _checkingUpdate = false;
      _updateNote = result.message;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    KagiTor.enabled().then((on) {
      if (mounted && on != torWanted) setState(() => torWanted = on);
    });
    CoverTraffic.enabled().then((on) {
      if (mounted && on != _cover) setState(() => _cover = on);
    });
    final data = DataScope.of(context);
    final key =
        '${data.notes.length}|${data.events.length}|${data.videos.length}';
    if (_started && key == _usageFor) return;
    // 設定画面を開いたら、いまの IP アドレスと国も自動で出す（画面に出すだけで、どこにも残さない）
    if (!_started) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _checkNet();
      });
    }
    _started = true;
    _usageFor = key;
    _refreshUsage();
  }

  void _loadAvatar(String email) {
    if (_avatarFor == email) return;
    _avatarFor = email;
    AvatarChoice.load(email).then((a) {
      if (mounted && _avatarFor == email) setState(() => _avatar = a);
    });
  }

  void _editAvatar(String email, String initial) {
    showAvatarEditor(
      context,
      current: _avatar,
      initial: initial,
      onChanged: (a) {
        setState(() => _avatar = a);
        a.save(email).catchError((Object _) {
          if (mounted) setState(() => _error = 'アイコンをこの端末に保存できませんでした。');
        });
      },
    );
  }

  Future<void> _refreshUsage() async {
    try {
      final u = await Media.usage();
      if (mounted) setState(() => _usage = u);
    } catch (_) {}
  }

  Future<void> _clearPending() async {
    setState(() => _clearing = true);
    try {
      await Media.clearPendingUploads();
      await _refreshUsage();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  void dispose() {
    _deletePassword.dispose();
    super.dispose();
  }

  Future<void> _confirmLogout() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('ログアウト'),
        content: const Text('どうしますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'keep'),
            child: const Text('PIN は残す'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'forget'),
            child: Text(
              'PIN も消す',
              style: TextStyle(color: KagiColors.of(context).danger),
            ),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    await SessionScope.of(context).logout(forgetPin: choice == 'forget');
  }

  Future<void> _confirmChangeServer() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('サーバーを変更'),
        content: const Text('ログアウトして接続先の設定に戻ります。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('変更する'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await SessionScope.of(context).changeServer();
  }

  Future<void> _runDelete() async {
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await SessionScope.of(context).deleteAccount(_deletePassword.text);
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _deleting = false;
        });
      }
    }
  }

  // サーバー上の容量（使った量・上限・使った割合のバー）
  Widget _storage(Map<String, dynamic>? usage) {
    final text = Theme.of(context).textTheme;
    final c = KagiColors.of(context);
    final storage = (usage?['storage'] as Map?)?.cast<String, dynamic>();
    final used =
        (storage?['used'] as num?) ??
        ((usage?['videos'] as Map?)?['bytes'] as num?);
    final limit = storage?['limit'] as num?;
    final ratio = (used != null && limit != null && limit > 0)
        ? (used / limit).clamp(0.0, 1.0).toDouble()
        : null;
    final percent = ratio == null
        ? null
        : ratio < 0.01
        ? '1% 未満'
        : '${(ratio * 100).toStringAsFixed(ratio < 0.1 ? 1 : 0)}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                storage?['limitKind'] == 'shared'
                    ? 'サーバー上の容量（全アカウントの合計）'
                    : 'サーバー上の容量',
                style: text.bodyMedium,
              ),
            ),
            Text(
              usage == null
                  ? '…'
                  : limit == null
                  ? formatBytes(used)
                  : '${formatBytes(used)} / ${formatBytes(limit)}',
              style: text.bodyLarge,
            ),
          ],
        ),
        if (ratio != null) ...[
          SizedBox(height: space(2)),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio < 0.004 ? 0.004 : ratio,
              minHeight: 6,
              color: ratio > 0.9 ? c.danger : c.accent,
              backgroundColor: c.panel2,
            ),
          ),
          SizedBox(height: space(1.5)),
          Row(
            children: [
              Expanded(
                child: Text(
                  storage?['limitKind'] == 'shared'
                      ? 'うち自分の分 ${formatBytes(storage?['mine'] as num?)}'
                      : storage?['limitKind'] == 'disk'
                      ? '上限はサーバーのディスクの空き容量'
                      : '1 アカウントあたりの上限',
                  style: text.bodySmall,
                ),
              ),
              Text('$percent 使用', style: text.bodySmall),
            ],
          ),
        ],
      ],
    );
  }

  List<Widget> _pendingRows(Map<String, dynamic>? usage) {
    final pending = (usage?['pending'] as Map?)?.cast<String, dynamic>();
    final count = (pending?['count'] as num?)?.toInt() ?? 0;
    if (count == 0) return const [];
    return [
      SizedBox(height: space(4)),
      _Row(
        label: '途中で止まった送信',
        value: '$count 件・${formatBytes(pending?['bytes'] as num?)}',
      ),
      Text(
        '送信中にアプリを閉じたり画面を消したりすると残ります。'
        '30 分たつと自動で消えますが、今すぐ消すこともできます。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      SizedBox(height: space(2)),
      KagiButton(
        label: '今すぐ片付ける',
        variant: KagiButtonVariant.ghost,
        busy: _clearing,
        onPressed: _clearing ? null : _clearPending,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final data = DataScope.of(context);
    final usage = _usage;
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    final viaTor =
        (kIsWeb && Uri.base.host.toLowerCase().endsWith('.onion')) ||
        KagiTor.active;
    final email = session.user?.email ?? '-';
    final initial = email.isEmpty || email == '-'
        ? '?'
        : email[0].toUpperCase();
    if (email != '-') _loadAvatar(email);

    return ListView(
      padding: EdgeInsets.fromLTRB(space(5), space(2), space(5), space(8)),
      children: [
        Text('設定', style: text.displayLarge),
        SizedBox(height: space(5)),
        KagiBanner(_error, kind: BannerKind.error),

        // アカウント
        KagiCard(
          child: Row(
            children: [
              Semantics(
                button: true,
                label: 'アイコンを変える',
                child: GestureDetector(
                  onTap: () => _editAvatar(email, initial),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      KagiAvatar(choice: _avatar, initial: initial),
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: c.panel2,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.panel, width: 2),
                          ),
                          child: Icon(
                            Icons.edit_rounded,
                            size: 11,
                            color: c.textDim,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: space(3.5)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatAnonId(email),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                    SizedBox(height: space(1)),
                    Text(
                      serverFixed ? 'ログイン中' : 'ログイン中 · ${session.server}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // アプリの更新（いちばん上に置いて、すぐ見つかるようにする）
        _Group(
          title: 'アプリ',
          children: [
            _SettingRow(
              icon: Icons.system_update,
              color: KagiHues.blue,
              title: _checkingUpdate ? '確かめています…' : '更新を確認',
              note:
                  '${_updateNote ?? '新しい版があれば、そのまま更新します'}\n${appVersionLabel()}',
              onTap: _checkingUpdate ? null : _checkUpdate,
            ),
            // .onion のアドレスで開いているときは、必ず Tor を通っている
            _SettingRow(
              icon: Icons.route_outlined,
              color: KagiHues.purple,
              title: '接続の経路',
              note: _connectingTor
                  ? 'Tor につないでいます…（30 秒ほどかかることがあります）'
                  : session.torMissing && torWanted
                  ? 'Tor につながっていません（押すとつなぎ直します）'
                  : KagiTor.active && KagiTor.usingBridges
                  ? (api.baseUrl.contains('.onion')
                        ? 'Snowflake（ブリッジ）経由の Tor で .onion につないでいます（Tor を遮断する回線でも使えます）'
                        : 'Snowflake（ブリッジ）経由で Tor を通っています（IP アドレスはサーバーにも見えません）')
                  : KagiTor.active
                  ? (api.baseUrl.contains('.onion')
                        ? 'Tor で .onion に直接つないでいます（IP アドレスはサーバーにも見えません）'
                        : 'Tor を通っています（IP アドレスはサーバーにも見えません）')
                  : viaTor
                  ? 'Tor（.onion）を通っています'
                  : KagiTor.supported
                  ? '通常のインターネット（押すと Tor に切り替え）'
                  : showOnionHint
                  ? '通常のインターネット（押すと、IP アドレスも隠す開き方を表示）'
                  : '通常のインターネット',
              badge: viaTor
                  ? 'Tor'
                  : (session.torMissing && torWanted ? '未接続' : '通常'),
              badgeColor: viaTor
                  ? c.ok
                  : (session.torMissing && torWanted ? c.danger : c.textDim),
              onTap: KagiTor.supported && !_connectingTor
                  ? _toggleTor
                  : showOnionHint
                  ? _showOnionHint
                  : null,
            ),
            _SettingRow(
              icon: Icons.blur_on,
              color: KagiHues.purple,
              title: '通信量の偽装',
              note: _cover
                  ? '使っている間、読み捨てのやり取りを混ぜて、操作の時刻と量を分かりにくくしています（1 時間に 1〜2MB ほど）'
                  : '止めています（押すと使います）',
              badge: _cover ? 'オン' : 'オフ',
              badgeColor: _cover ? c.ok : c.textDim,
              onTap: _toggleCover,
            ),
            _SettingRow(
              icon: Icons.public,
              color: KagiHues.teal,
              title: _checkingNet ? '確かめています…' : 'いまの IP アドレスと国',
              note: _netNote ?? '押すと調べます（記録はしません）',
              onTap: _checkingNet ? null : _checkNet,
            ),
          ],
        ),

        const AppearanceSelector(),

        // 保存しているもの
        KagiCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const KagiSectionLabel('保存しているもの'),
              Row(
                children: [
                  _Stat(
                    value: '${data.notes.length}',
                    label: 'メモ',
                    color: KagiHues.orange,
                  ),
                  SizedBox(width: space(2)),
                  _Stat(
                    value: '${data.events.length}',
                    label: '予定',
                    color: KagiHues.blue,
                  ),
                  SizedBox(width: space(2)),
                  _Stat(
                    value: '${data.videos.length}',
                    label: '動画',
                    color: KagiHues.pink,
                  ),
                  SizedBox(width: space(2)),
                  _Stat(
                    value: usage == null ? '…' : '${usage['shares'] ?? 0}',
                    label: '共有リンク',
                    color: KagiHues.green,
                  ),
                ],
              ),
              SizedBox(height: space(4)),
              _storage(usage),
              ..._pendingRows(usage),
            ],
          ),
        ),

        _Group(
          title: 'セキュリティ',
          children: [
            _SettingRow(
              icon: Icons.lock_outline,
              color: KagiHues.blue,
              title: '今すぐロック',
              note: 'PIN の入力画面に戻ります',
              onTap: session.lock,
            ),
            _SettingRow(
              icon: Icons.lock_clock_outlined,
              color: KagiHues.blue,
              title: 'アプリを離れたらすぐロック',
              note: session.lockImmediately
                  ? 'ほかのアプリに切り替えた瞬間にロックします（動画の送受信は続きます）'
                  : '裏に回して 2 分たつとロックします（押すと、離れた瞬間にロック）',
              badge: session.lockImmediately ? 'オン' : 'オフ',
              badgeColor: session.lockImmediately ? c.ok : c.textDim,
              onTap: () => session.setLockImmediately(!session.lockImmediately),
            ),
            if (session.bioSupported)
              _SettingRow(
                icon: Icons.fingerprint,
                color: KagiHues.pink,
                title: _bioBusy ? '確かめています…' : '${session.bioLabel} でロック解除',
                note:
                    _bioNote ??
                    (session.bioEnabled
                        ? 'オン（押すとオフにします。PIN も使えます）'
                        : 'オフ（押すと設定します。PIN も使えます）'),
                badge: session.bioEnabled ? 'オン' : 'オフ',
                badgeColor: session.bioEnabled ? c.ok : c.textDim,
                onTap: _bioBusy ? null : () => _toggleBio(session),
              ),
            _SettingRow(
              icon: Icons.password,
              color: KagiHues.teal,
              title: 'パスワードを変更',
              note: '変えても中身はそのまま読めます',
              onTap: () => Navigator.of(
                context,
              ).push(KagiRoute(builder: (_) => const ChangePasswordScreen())),
            ),
            _SettingRow(
              icon: Icons.key_outlined,
              color: KagiHues.orange,
              title: '回復キー',
              note: session.hasRecoveryKey
                  ? '控えをなくしたら作り直せます'
                  : 'パスワードを忘れたときの備えです',
              badge: session.hasRecoveryKey ? '登録済み' : '未登録',
              badgeColor: session.hasRecoveryKey ? c.ok : c.warn,
              onTap: () => Navigator.of(context)
                  .push(KagiRoute(builder: (_) => const RecoveryKeyScreen())),
            ),
            _SettingRow(
              icon: Icons.devices_outlined,
              color: KagiHues.purple,
              title: 'ログイン中の端末',
              note: '無くした端末をここからログアウト',
              onTap: () =>
                  Navigator.of(context)
                      .push(KagiRoute(builder: (_) => const SessionsScreen())),
            ),
            _SettingRow(
              icon: Icons.link,
              color: KagiHues.green,
              title: '共有リンクを管理',
              note: '発行したリンクの確認・削除',
              onTap: () =>
                  Navigator.of(context)
                      .push(KagiRoute(builder: (_) => const SharesScreen())),
            ),
            if (!serverFixed)
              _SettingRow(
                icon: Icons.dns_outlined,
                color: KagiHues.gray,
                title: 'サーバーを変更',
                note: '別の場所で動かしているサーバーに切り替えます',
                onTap: _confirmChangeServer,
              ),
          ],
        ),

        _Group(
          title: 'プライバシー',
          children: [
            _ExpandRow(
              icon: Icons.phone_iphone,
              color: KagiHues.blue,
              title: 'この端末に置いてあるもの',
              body: _Facts(
                tone: KagiHues.blue,
                items: const [
                  (true, 'PIN で包んだ鍵'),
                  (true, 'ログイン用のトークン'),
                  (true, '暗号化されたままの動画のキャッシュ'),
                ],
                note: 'PIN を $maxPinFailures 回続けて間違えると、この端末の鍵は自動で消えます。',
              ),
            ),
            const _ExpandRow(
              icon: Icons.visibility_outlined,
              color: KagiHues.purple,
              title: '管理者から見えるもの',
              body: _Facts(
                heading: '見える',
                items: [
                  (true, 'アカウント ID の先頭 8 文字と登録日'),
                  (true, 'メモ・予定・動画の件数と、おおよその大きさ'),
                  (true, 'メールの確認が済んだか・回復キーの有無'),
                ],
                heading2: '見えない（端末で暗号化・記録しない）',
                items2: [
                  (false, 'メールアドレス・ログインした日時'),
                  (false, 'メモ・予定・動画の中身'),
                  (false, 'ファイル名・サムネイル'),
                  (false, '共有リンクの鍵（# より後ろ）'),
                  (false, 'アカウント削除の申請'),
                ],
                note: '長いパスワードと回復キーを大切にしてください。',
              ),
            ),
          ],
        ),

        _Group(
          children: [
            _SettingRow(
              icon: Icons.logout,
              color: KagiHues.gray,
              title: 'ログアウト',
              onTap: _confirmLogout,
            ),
          ],
        ),

        _Group(
          title: '危険な操作',
          children: [
            _SettingRow(
              icon: Icons.delete_outline,
              color: KagiHues.red,
              title: 'アカウントを削除',
              note: 'すべてのデータがサーバーから消えます',
              danger: true,
              onTap: () => setState(() => _showDelete = !_showDelete),
            ),
          ],
        ),
        if (_showDelete)
          KagiCard(
            borderColor: c.danger.withValues(alpha: 0.4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本当に削除しますか？',
                  style: text.titleMedium?.copyWith(color: c.danger),
                ),
                SizedBox(height: space(2)),
                Text(
                  'メモ・予定・動画・共有リンクがサーバーから完全に消えます。元に戻せません。',
                  style: text.bodyMedium,
                ),
                SizedBox(height: space(4)),
                KagiField(
                  label: '確認のためパスワードを入力',
                  hint: 'パスワード',
                  controller: _deletePassword,
                  obscure: true,
                  onChanged: (_) => setState(() {}),
                ),
                KagiButton(
                  label: '完全に削除する',
                  variant: KagiButtonVariant.danger,
                  busy: _deleting,
                  onPressed: _deleting || _deletePassword.text.isEmpty
                      ? null
                      : _runDelete,
                ),
                SizedBox(height: space(2)),
                KagiButton(
                  label: 'やめる',
                  variant: KagiButtonVariant.quiet,
                  onPressed: _deleting
                      ? null
                      : () => setState(() {
                          _showDelete = false;
                          _deletePassword.clear();
                        }),
                ),
              ],
            ),
          ),
        // 国の対応表の出典（CC BY 4.0 の決まりで表示する）
        SizedBox(height: space(6)),
        Text(
          '国の判定: IP Geolocation by DB-IP',
          textAlign: TextAlign.center,
          style: text.bodySmall,
        ),
      ],
    );
  }
}

/// 件数を 1 つ大きく見せる小さな箱
class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, required this.color});

  final String value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    return Expanded(
      child: Container(
        padding: EdgeInsets.symmetric(vertical: space(3), horizontal: space(1)),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(KagiRadius.md),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: Color.lerp(color, c.text, 0.25),
                height: 1.2,
              ),
            ),
            SizedBox(height: space(0.5)),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// 見出しと、線で区切った行をまとめた枠（iPhone の設定アプリのような並び）
class _Group extends StatelessWidget {
  const _Group({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: space(3)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: EdgeInsets.only(left: space(1), top: space(2)),
              child: KagiSectionLabel(title!),
            ),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: c.panel,
              border: Border.all(color: c.line),
              borderRadius: BorderRadius.circular(KagiRadius.lg),
              boxShadow: kagiSoftShadow(context),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  for (var i = 0; i < children.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        indent: 60,
                        color: c.line,
                      ),
                    children[i],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RowIcon extends StatelessWidget {
  const _RowIcon(this.icon, {this.color, this.danger = false});

  final IconData icon;
  final Color? color;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? (danger ? KagiHues.red : KagiHues.blue);
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(KagiRadius.sm),
      ),
      child: Icon(icon, size: 18, color: Colors.white),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    this.color,
    required this.title,
    this.note,
    this.badge,
    this.badgeColor,
    this.danger = false,
    this.onTap,
  });

  final IconData icon;
  final Color? color;
  final String title;
  final String? note;
  final String? badge;
  final Color? badgeColor;
  final bool danger;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: space(3.5),
          vertical: space(3.5),
        ),
        child: Row(
          children: [
            _RowIcon(icon, color: color, danger: danger),
            SizedBox(width: space(3.5)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: text.bodyLarge?.copyWith(
                      color: danger ? c.danger : null,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (note != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(note!, style: text.bodySmall),
                    ),
                ],
              ),
            ),
            if (badge != null) ...[
              SizedBox(width: space(2)),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: space(2),
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: (badgeColor ?? c.accent).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badge!,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: badgeColor ?? c.accent,
                  ),
                ),
              ),
            ],
            SizedBox(width: space(1)),
            Icon(Icons.chevron_right, size: 20, color: c.textFaint),
          ],
        ),
      ),
    );
  }
}

/// 「見える / 見えない」などを印つきの短い箇条書きで並べる
class _Facts extends StatelessWidget {
  const _Facts({
    this.heading,
    required this.items,
    this.tone,
    this.heading2,
    this.items2 = const [],
    this.note,
  });

  final String? heading;
  final List<(bool, String)> items;

  /// 1 つ目の箇条書きの色。null なら「見える」（橙）。端末に置くものは青にする
  final Color? tone;
  final String? heading2;
  final List<(bool, String)> items2;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    final first = tone ?? c.warn;
    Widget head(String label, Color color, IconData icon) => Padding(
      padding: EdgeInsets.only(bottom: space(2)),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: space(2.5), vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            SizedBox(width: space(1.5)),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
    Widget line((bool, String) item) {
      final (shown, label) = item;
      final color = shown ? first : c.ok;
      return Padding(
        padding: EdgeInsets.only(bottom: space(1.5)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                shown
                    ? (tone != null
                          ? Icons.check_circle
                          : Icons.visibility_outlined)
                    : Icons.lock,
                size: 16,
                color: color,
              ),
            ),
            SizedBox(width: space(2)),
            Expanded(child: Text(label, style: text.bodyMedium)),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading != null) head(heading!, first, Icons.visibility_outlined),
        for (final item in items) line(item),
        if (heading2 != null) ...[
          SizedBox(height: space(1.5)),
          head(heading2!, c.ok, Icons.lock),
        ],
        for (final item in items2) line(item),
        if (note != null) ...[
          SizedBox(height: space(1)),
          Container(
            width: double.infinity,
            padding: EdgeInsets.all(space(2.5)),
            decoration: BoxDecoration(
              color: KagiHues.blue.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(KagiRadius.sm),
              border: const Border(
                left: BorderSide(color: KagiHues.blue, width: 3),
              ),
            ),
            child: Text(note!, style: text.bodySmall),
          ),
        ],
      ],
    );
  }
}

/// 押すと説明が開く行（長い説明を最初は畳んでおく）
class _ExpandRow extends StatefulWidget {
  const _ExpandRow({
    required this.icon,
    this.color,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final Color? color;
  final String title;
  final Widget body;

  @override
  State<_ExpandRow> createState() => _ExpandRowState();
}

class _ExpandRowState extends State<_ExpandRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: () => setState(() => _open = !_open),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: space(3.5),
          vertical: space(3.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _RowIcon(widget.icon, color: widget.color),
                SizedBox(width: space(3.5)),
                Expanded(
                  child: Text(
                    widget.title,
                    style: text.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(Icons.expand_more, size: 20, color: c.textFaint),
                ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: _open
                  ? Padding(
                      // 開いた中身は左右いっぱいに広げて、カードの真ん中に置く
                      padding: EdgeInsets.only(top: space(3)),
                      child: widget.body,
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: space(2)),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
          ),
          Text(value, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ),
    );
  }
}

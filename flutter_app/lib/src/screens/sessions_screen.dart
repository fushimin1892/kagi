library;

import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/ui.dart';

/// ログイン中の端末の一覧。無くした端末を、ここから遠隔でログアウトできる。
/// サーバーが持っているのは大まかな種類（Android / ブラウザ）と期限の日付だけ
class SessionsScreen extends StatefulWidget {
  const SessionsScreen({super.key});

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionItem {
  _SessionItem(Map<String, dynamic> j)
    : id = j['id'] as String,
      device = j['device'] as String?,
      remember = j['remember'] == true,
      expiresOn = (j['expiresOn'] as String?) ?? '',
      current = j['current'] == true;

  final String id;
  final String? device;
  final bool remember;
  final String expiresOn;
  final bool current;

  String get label => switch (device) {
    'android' => 'Android アプリ',
    'ios' => 'iPhone アプリ',
    'web' => 'ブラウザ',
    _ => '端末（種類は不明）',
  };

  IconData get icon => switch (device) {
    'android' => Icons.phone_android,
    'ios' => Icons.phone_iphone,
    'web' => Icons.language,
    _ => Icons.devices_other,
  };
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<_SessionItem>? _items;
  String? _error;
  String? _done;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await api.get('/api/auth/sessions');
      final items = (res['items'] as List)
          .map((e) => _SessionItem((e as Map).cast<String, dynamic>()))
          .toList();
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _items ??= const [];
        });
      }
    }
  }

  Future<bool> _confirm(String title, String body) async {
    final c = KagiColors.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.panel,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('ログアウト', style: TextStyle(color: c.danger)),
          ),
        ],
      ),
    );
    return yes == true;
  }

  Future<void> _logout({String? id}) async {
    final all = id == null;
    final ok = await _confirm(
      all ? 'ほかの端末をすべてログアウト' : 'この端末をログアウト',
      'その端末では、パスワードでログインし直すまで使えなくなります。',
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _done = null;
      _error = null;
    });
    try {
      final res = await api.post(
        '/api/auth/sessions/logout',
        all ? {'others': true} : {'id': id},
      );
      final n = (res['count'] as num?)?.toInt() ?? 0;
      _done = n > 0 ? '$n 台の端末をログアウトしました' : 'ログアウトする端末はありませんでした';
      await _load();
    } catch (err) {
      _error = '$err';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final c = KagiColors.of(context);
    final others = items?.where((s) => !s.current).length ?? 0;
    return KagiScreen(
      children: [
        KagiTopBar(
          onBack: () => Navigator.of(context).pop(),
          title: 'ログイン中の端末',
        ),
        KagiBanner(_error, kind: BannerKind.error),
        KagiBanner(_done, kind: BannerKind.ok),
        if (items == null)
          const KagiLoading()
        else ...[
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: c.panel,
              border: Border.all(color: c.line),
              borderRadius: BorderRadius.circular(KagiRadius.lg),
              boxShadow: kagiSoftShadow(context),
            ),
            child: Column(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, thickness: 1, indent: 60, color: c.line),
                  _row(context, items[i]),
                ],
              ],
            ),
          ),
          SizedBox(height: space(3)),
          Text(
            '無くした端末は、ここからログアウトできます。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (others > 0) ...[
            SizedBox(height: space(5)),
            KagiButton(
              label: 'ほかの端末をすべてログアウト',
              variant: KagiButtonVariant.danger,
              busy: _busy,
              onPressed: _busy ? null : () => _logout(),
            ),
          ],
        ],
      ],
    );
  }

  Widget _row(BuildContext context, _SessionItem s) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    final hue = s.device == 'android'
        ? KagiHues.green
        : s.device == 'web'
        ? KagiHues.blue
        : KagiHues.gray;
    final until = s.expiresOn.replaceAll('-', '/');
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: space(3.5), vertical: space(3)),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: hue,
              borderRadius: BorderRadius.circular(KagiRadius.sm),
            ),
            child: Icon(s.icon, size: 18, color: Colors.white),
          ),
          SizedBox(width: space(3.5)),
          Expanded(
            // 読み上げでも「ブラウザ（この端末）・期限」とまとめて伝える
            child: Semantics(
              container: true,
              label: '${s.label}${s.current ? '（この端末）' : ''}・$until まで',
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.label,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (s.current) ...[
                        SizedBox(width: space(2)),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: space(2),
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: c.ok.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            'この端末',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: c.ok,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('$until まで', style: text.bodySmall),
                  ),
                ],
              ),
            ),
          ),
          if (!s.current)
            TextButton(
              onPressed: _busy ? null : () => _logout(id: s.id),
              style: TextButton.styleFrom(foregroundColor: c.danger),
              child: const Text('ログアウト'),
            ),
        ],
      ),
    );
  }
}

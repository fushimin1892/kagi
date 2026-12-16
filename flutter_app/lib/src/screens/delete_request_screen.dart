library;

import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/ui.dart';

/// パスワードも回復キーも無いときの、アカウント削除。
/// 登録したメールアドレスに届くリンクを本人が開いて決める（管理者は関わらず、何も見ない）
class DeleteRequestScreen extends StatefulWidget {
  const DeleteRequestScreen({super.key, this.email = ''});

  final String email;

  @override
  State<DeleteRequestScreen> createState() => _DeleteRequestScreenState();
}

class _DeleteRequestScreenState extends State<DeleteRequestScreen> {
  late final _email = TextEditingController(text: widget.email);
  bool _busy = false;
  bool _done = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  bool get _canSend => !_busy && _email.text.trim().contains('@');

  Future<void> _send() async {
    if (!_canSend) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await api.post('/api/support/delete-request', {
        'email': _email.text.trim(),
      }, timeout: const Duration(seconds: 30));
      if (mounted) {
        setState(() {
          _busy = false;
          _done = true;
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$err';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return KagiScreen(
      children: [
        KagiTopBar(
          onBack: () => Navigator.of(context).pop(),
          title: 'アカウント削除の申請',
        ),
        KagiBanner(_error, kind: BannerKind.error),
        if (_done) ...[
          const KagiBanner(
            '登録があれば、確認のメールを送りました。\n\nリンクを開いて「削除する」を押すと削除されます（1 時間有効）。そのあと同じアドレスで登録し直せます。',
            kind: BannerKind.ok,
          ),
          KagiButton(
            label: 'ログイン画面に戻る',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ] else ...[
          KagiCard(
            child: Text(
              'パスワードか回復キーが無いと、誰にも中身を戻せません。\n\n・パスワードが分かる：「設定」から自分で削除\n・回復キーがある：前の画面でパスワードを決め直す\n・どちらも無い：確認のメールから削除（データはすべて消えます）\n\nメールにも入れないときは削除できません。中身は暗号化されたままです。',
              style: text.bodyMedium,
            ),
          ),
          SizedBox(height: space(2)),
          KagiField(
            label: '登録したメールアドレス',
            hint: 'you@example.com',
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => setState(() {}),
          ),
          KagiButton(
            label: _busy ? '送っています…' : '確認のメールを送る',
            busy: _busy,
            onPressed: _canSend ? _send : null,
          ),
          SizedBox(height: space(2)),
          Text(
            '申請したことは、管理者には伝わりません。',
            textAlign: TextAlign.center,
            style: text.bodySmall,
          ),
        ],
      ],
    );
  }
}

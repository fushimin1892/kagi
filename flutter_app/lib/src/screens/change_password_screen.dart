library;

import 'package:flutter/material.dart';

import '../password_rules.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';

class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _done = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _mismatch => _confirm.text.isNotEmpty && _confirm.text != _next.text;
  bool get _canSubmit =>
      _current.text.isNotEmpty &&
      passwordProblem(
            _next.text,
            email: SessionScope.of(context).user?.email ?? '',
          ) ==
          null &&
      _confirm.text == _next.text &&
      _next.text != _current.text &&
      !_busy;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.of(context)
          .changePassword(current: _current.text, next: _next.text);
      if (mounted) setState(() => _done = true);
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return KagiScreen(
      children: [
        KagiTopBar(
          onBack: () => Navigator.of(context).pop(),
          title: 'パスワードの変更',
        ),
        KagiBanner(_error, kind: BannerKind.error),
        if (_done) ...[
          const KagiBanner(
            'パスワードを変更しました。他の端末では再ログインが必要です。',
            kind: BannerKind.ok,
          ),
          KagiButton(
            label: '設定に戻る',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ] else ...[
          KagiCard(
            child: Text(
              'メモ・予定・動画はそのまま読めます。\n\nほかの端末は入り直しになります。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          SizedBox(height: space(2)),
          KagiField(
            label: '現在のパスワード',
            hint: '現在のパスワード',
            controller: _current,
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
          KagiField(
            label: '新しいパスワード',
            hint: passwordHint,
            controller: _next,
            obscure: true,
            helper: _next.text.isEmpty
                ? null
                : passwordProblem(
                    _next.text,
                    email: SessionScope.of(context).user?.email ?? '',
                  ),
            onChanged: (_) => setState(() {}),
          ),
          KagiField(
            label: '新しいパスワード（確認）',
            hint: 'もう一度入力',
            controller: _confirm,
            obscure: true,
            errorText: _mismatch ? 'パスワードが一致しません' : null,
            onChanged: (_) => setState(() {}),
          ),
          KagiButton(
            label: _busy ? '鍵を包み直しています…' : '変更する',
            onPressed: _canSubmit ? _submit : null,
            busy: _busy,
          ),
          SizedBox(height: space(5)),
          Text(
            '新しいパスワードも復旧できません。必ず控えを残してください。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: KagiColors.of(context).warn),
          ),
        ],
      ],
    );
  }
}

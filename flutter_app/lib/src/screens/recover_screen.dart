library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../crypto.dart' as c;
import '../password_rules.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/recovery_key_card.dart';
import '../widgets/ui.dart';

class RecoverScreen extends StatefulWidget {
  const RecoverScreen({super.key});

  @override
  State<RecoverScreen> createState() => _RecoverScreenState();
}

class _RecoverScreenState extends State<RecoverScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  int get _codeLength => c.normalizeRecoveryCode(_code.text).length;

  bool get _canUnlock =>
      !_busy && _email.text.trim().length > 3 && _codeLength == 32;

  bool get _canFinish =>
      !_busy &&
      passwordProblem(_password.text, email: _email.text) == null &&
      _password.text == _confirm.text;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) setState(() => _busy = false);
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final code = session.recoveryCodeToShow;

    if (code != null && session.stage == Stage.recover) {
      return KagiScreen(
        children: [
          SizedBox(height: space(6)),
          const KagiTitle(
            '新しい回復キー',
            subtitle: 'さきほど使ったキーは無効になりました。こちらを控えてください。',
          ),
          RecoveryKeyCard(
            code: code,
            doneLabel: '控えました。PIN の登録へ',
            onDone: session.acknowledgeRecoveryCode,
          ),
        ],
      );
    }

    if (session.recoveryUnlocked) {
      return KagiScreen(
        children: [
          SizedBox(height: space(6)),
          KagiTitle(
            '新しいパスワード',
            subtitle: '${session.recoveryEmail} の鍵を取り出せました。',
          ),
          KagiBanner(_error, kind: BannerKind.error),
          const KagiBanner('データはそのまま残ります。ほかの端末は入り直しになります。'),
          KagiField(
            label: '新しいパスワード',
            hint: passwordHint,
            controller: _password,
            obscure: true,
            autofocus: true,
            helper: _password.text.isEmpty
                ? null
                : passwordProblem(_password.text, email: _email.text),
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
          ),
          KagiField(
            label: 'もう一度入力',
            hint: '確認のため',
            controller: _confirm,
            obscure: true,
            errorText:
                _confirm.text.isNotEmpty && _confirm.text != _password.text
                ? '一致していません'
                : null,
            textInputAction: TextInputAction.go,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (_canFinish) {
                _run(() => session.finishRecovery(_password.text));
              }
            },
          ),
          SizedBox(height: space(4)),
          KagiButton(
            label: _busy ? '鍵を包み直しています…' : 'パスワードを設定する',
            busy: _busy,
            onPressed: _canFinish
                ? () => _run(() => session.finishRecovery(_password.text))
                : null,
          ),
          SizedBox(height: space(3)),
          KagiButton(
            label: 'やめる',
            variant: KagiButtonVariant.quiet,
            onPressed: _busy ? null : session.cancelRecovery,
          ),
        ],
      );
    }

    return KagiScreen(
      children: [
        SizedBox(height: space(6)),
        const KagiTitle('パスワードを忘れた', subtitle: '登録したときに控えた回復キーを入力してください。'),
        KagiBanner(_error, kind: BannerKind.error),
        KagiField(
          label: 'メールアドレス',
          hint: 'you@example.com',
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() {}),
        ),
        KagiField(
          label: '回復キー',
          hint: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
          helper: _code.text.isEmpty
              ? '大文字・小文字やハイフンは気にしなくて大丈夫です'
              : '$_codeLength / 32 文字',
          controller: _code,
          textInputAction: TextInputAction.go,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (_canUnlock) _unlock(session);
          },
        ),
        SizedBox(height: space(2)),
        KagiButton(
          label: '貼り付ける',
          variant: KagiButtonVariant.quiet,
          onPressed: _busy
              ? null
              : () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  final text = data?.text;
                  if (text != null && text.trim().isNotEmpty) {
                    _code.text = text.trim();
                    if (mounted) setState(() {});
                  }
                },
        ),
        SizedBox(height: space(3)),
        KagiButton(
          label: _busy ? '鍵を取り出しています…' : '次へ',
          busy: _busy,
          onPressed: _canUnlock ? () => _unlock(session) : null,
        ),
        SizedBox(height: space(3)),
        KagiButton(
          label: 'ログイン画面に戻る',
          variant: KagiButtonVariant.quiet,
          onPressed: _busy ? null : session.cancelRecovery,
        ),
        SizedBox(height: space(6)),
        Text(
          '回復キーが無いと、パスワードは戻せません。\n管理者も鍵を持っていません。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  void _unlock(SessionController session) => _run(
    () => session.startRecovery(email: _email.text.trim(), code: _code.text),
  );
}

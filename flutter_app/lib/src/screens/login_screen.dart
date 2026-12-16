library;

import 'package:flutter/material.dart';

import '../session.dart';
import '../theme.dart';
import '../widgets/onion_hint.dart';
import '../widgets/ui.dart';
import 'delete_request_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _remember = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final session = SessionScope.of(context);
      final prefill = session.loginPrefill;
      if (prefill != null && _email.text.isEmpty) {
        setState(() => _email.text = prefill);
        session.loginPrefill = null;
      }
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      _email.text.trim().length > 3 && _password.text.isNotEmpty && !_busy;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      SessionScope.of(context).clearNotice();
      await SessionScope.of(context).login(
        email: _email.text.trim(),
        password: _password.text,
        remember: _remember,
      );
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

    return KagiScreen(
      children: [
        SizedBox(height: space(10)),
        Center(
          child: Column(
            children: [
              const KagiBadge(Icons.lock_outline),
              SizedBox(height: space(4)),
              Text('おかえりなさい', style: Theme.of(context).textTheme.displayLarge),
              SizedBox(height: space(1)),
              Text(
                'メールアドレス（または ID）とパスワードでログイン',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
        SizedBox(height: space(8)),
        KagiBanner(session.notice, kind: BannerKind.warn),
        KagiBanner(_error, kind: BannerKind.error),
        KagiField(
          label: 'メールアドレス または ID',
          hint: 'you@example.com / kxxxxxxxx-…',
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() {}),
        ),
        KagiField(
          label: 'パスワード',
          hint: 'パスワード',
          controller: _password,
          obscure: true,
          textInputAction: TextInputAction.go,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        _RememberRow(
          value: _remember,
          onChanged: (v) => setState(() => _remember = v),
        ),
        SizedBox(height: space(5)),
        KagiButton(
          label: _busy ? '鍵を作っています…' : 'ログイン',
          onPressed: _canSubmit ? _submit : null,
          busy: _busy,
        ),
        SizedBox(height: space(4)),
        KagiButton(
          label: '新規登録はこちら',
          variant: KagiButtonVariant.quiet,
          onPressed: () => session.goto(Stage.register),
        ),
        KagiButton(
          label: 'パスワードを忘れた（回復キーを使う）',
          variant: KagiButtonVariant.quiet,
          onPressed: () => session.goto(Stage.recover),
        ),
        KagiButton(
          label: 'パスワードを忘れた（アカウント削除申請）',
          variant: KagiButtonVariant.quiet,
          onPressed: () => Navigator.of(context).push(
            KagiRoute(
              builder: (_) => DeleteRequestScreen(email: _email.text.trim()),
            ),
          ),
        ),
        // ふつうのブラウザで開いている人に、.onion の案内（ブラウザ版だけ。ほかのボタンの位置は変えない）
        const OnionHint(),
        if (!serverFixed) ...[
          SizedBox(height: space(8)),
          KagiButton(
            label: 'サーバーを変更',
            variant: KagiButtonVariant.quiet,
            onPressed: () => session.goto(Stage.server),
          ),
        ],
      ],
    );
  }
}

class _RememberRow extends StatelessWidget {
  const _RememberRow({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    // 読み上げでは「チェックボックス・オン/オフ」として伝える（見た目は自前の四角）
    return Semantics(
      checked: value,
      label: 'ログインを保持する。次からは PIN だけでホームを開けます',
      excludeSemantics: true,
      // 中の InkWell の「押す」は excludeSemantics で隠れるので、ここで読み上げ側に渡す
      onTap: () => onChanged(!value),
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(KagiRadius.sm),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: space(2)),
          child: Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: value
                      ? KagiColors.of(context).accent
                      : Colors.transparent,
                  border: Border.all(
                    color: value
                        ? KagiColors.of(context).accent
                        : KagiColors.of(context).line,
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(KagiRadius.sm),
                ),
                alignment: Alignment.center,
                child: value
                    ? const Text(
                        '✓',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    : null,
              ),
              SizedBox(width: space(3)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ログインを保持する',
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    Text(
                      '次からは PIN だけでホームを開けます',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

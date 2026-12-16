library;

import 'package:flutter/material.dart';

import '../anon_id.dart';
import '../password_rules.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import '../secret_clipboard.dart';

({int level, String label, Color color}) _score(
  BuildContext context,
  String pw,
) {
  if (pw.isEmpty) {
    return (level: 0, label: '', color: KagiColors.of(context).line);
  }
  var score = 0;
  if (pw.length >= 8) score++;
  if (pw.length >= 12) score++;
  if (RegExp('[a-z]').hasMatch(pw) && RegExp('[A-Z]').hasMatch(pw)) score++;
  if (RegExp(r'\d').hasMatch(pw)) score++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(pw)) score++;

  const labels = ['短すぎます', '弱い', 'もう少し', 'まずまず', '強い', 'とても強い'];
  final colors = [
    KagiColors.of(context).danger,
    KagiColors.of(context).danger,
    KagiColors.of(context).warn,
    KagiColors.of(context).warn,
    KagiColors.of(context).ok,
    KagiColors.of(context).ok,
  ];
  final i = score > 5 ? 5 : score;
  return (level: score, label: labels[i], color: colors[i]);
}

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  /// メールアドレスなし（ID だけ）で登録する
  bool _anonymous = false;
  String _anonId = generateAnonId();
  bool _copied = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _mismatch =>
      _confirm.text.isNotEmpty && _confirm.text != _password.text;

  String get _name => _anonymous ? _anonId : _email.text.trim();

  bool get _canSubmit =>
      (_anonymous ||
          RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(_email.text.trim())) &&
      passwordProblem(_password.text, email: _name) == null &&
      _confirm.text == _password.text &&
      !_busy;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.of(
        context,
      ).register(email: _name, password: _password.text, anonymous: _anonymous);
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
    final strength = _score(context, _password.text);

    return KagiScreen(
      children: [
        KagiTopBar(onBack: () => session.goto(Stage.login)),
        KagiTitle(
          '新規登録',
          subtitle: _anonymous
              ? 'メールアドレスも個人情報も登録しません'
              : 'メールアドレスとパスワードだけで始められます',
        ),
        KagiBanner(_error, kind: BannerKind.error),
        Padding(
          padding: EdgeInsets.only(bottom: space(4)),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('メールで登録')),
              ButtonSegment(value: true, label: Text('メールなし（ID）')),
            ],
            selected: {_anonymous},
            showSelectedIcon: false,
            onSelectionChanged: (v) => setState(() {
              _anonymous = v.first;
              _error = null;
            }),
          ),
        ),
        if (_anonymous)
          KagiCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('あなたの ID', style: Theme.of(context).textTheme.bodySmall),
                SizedBox(height: space(1.5)),
                Semantics(
                  label: formatAnonId(_anonId),
                  excludeSemantics: true,
                  child: Text(
                    formatAnonId(_anonId),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: KagiColors.of(context).text,
                    ),
                  ),
                ),
                SizedBox(height: space(2)),
                Text(
                  'ログインには、この ID とパスワードが要ります。必ず控えてください。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                SizedBox(height: space(3)),
                Row(
                  children: [
                    Expanded(
                      child: KagiButton(
                        label: _copied ? 'コピーしました' : 'ID をコピー',
                        variant: KagiButtonVariant.ghost,
                        onPressed: () async {
                          await copySecret(formatAnonId(_anonId));
                          if (mounted) setState(() => _copied = true);
                        },
                      ),
                    ),
                    SizedBox(width: space(2)),
                    Expanded(
                      child: KagiButton(
                        label: '別の ID にする',
                        variant: KagiButtonVariant.quiet,
                        onPressed: () => setState(() {
                          _anonId = generateAnonId();
                          _copied = false;
                        }),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          )
        else
          KagiField(
            label: 'メールアドレス',
            hint: 'you@example.com',
            helper: '確認メールの送り先になります',
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => setState(() {}),
          ),
        KagiField(
          label: 'パスワード',
          hint: passwordHint,
          controller: _password,
          obscure: true,
          helper: _password.text.isEmpty
              ? null
              : passwordProblem(_password.text, email: _name),
          onChanged: (_) => setState(() {}),
        ),
        if (_password.text.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(bottom: space(4)),
            child: Row(
              children: [
                for (var i = 0; i < 5; i++)
                  Expanded(
                    child: Container(
                      height: 3,
                      margin: EdgeInsets.only(right: i < 4 ? 4 : space(3)),
                      decoration: BoxDecoration(
                        color: i < strength.level
                            ? strength.color
                            : KagiColors.of(context).line,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Text(
                  strength.label,
                  style: TextStyle(fontSize: 11.5, color: strength.color),
                ),
              ],
            ),
          ),
        KagiField(
          label: 'パスワード（確認）',
          hint: 'もう一度入力',
          controller: _confirm,
          obscure: true,
          errorText: _mismatch ? 'パスワードが一致しません' : null,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        KagiButton(
          label: _busy
              ? '鍵を作っています…'
              : _anonymous
              ? 'ID で登録する'
              : '登録して確認メールを送る',
          onPressed: _canSubmit ? _submit : null,
          busy: _busy,
        ),
        SizedBox(height: space(6)),
        KagiCard(
          borderColor: KagiColors.of(context).warn.withValues(alpha: 0.35),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '⚠ パスワードは復旧できません',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(color: KagiColors.of(context).warn),
              ),
              SizedBox(height: space(2)),
              Text(
                'パスワードを忘れると、管理者でも中身を取り出せません。必ず控えてください。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

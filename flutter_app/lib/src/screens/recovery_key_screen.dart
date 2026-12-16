library;

import 'package:flutter/material.dart';

import '../session.dart';
import '../theme.dart';
import '../widgets/recovery_key_card.dart';
import '../widgets/ui.dart';

class RecoveryKeyScreen extends StatefulWidget {
  const RecoveryKeyScreen({super.key});

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  bool _busy = false;
  String? _error;
  String? _info;
  SessionController? _session;
  final _password = TextEditingController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _session = SessionScope.of(context);
  }

  @override
  void dispose() {
    final session = _session;
    if (session != null && session.recoveryCodeToShow != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => session.acknowledgeRecoveryCode(),
      );
    }
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await action();
      _password.clear();
      if (mounted) {
        setState(() {
          _busy = false;
          _info = done;
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _busy = false;
        });
      }
    }
  }

  Future<void> _confirmRemove(SessionController session) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('回復キーをやめますか？'),
        content: const Text('パスワードを忘れると、中身を取り出せなくなります。管理者も開けません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('やめない'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              '預けるのをやめる',
              style: TextStyle(color: KagiColors.of(context).danger),
            ),
          ),
        ],
      ),
    );
    if (yes == true) {
      await _run(
        () => session.removeRecoveryKey(_password.text),
        done: '回復キーを取り消しました。',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final code = session.recoveryCodeToShow;

    return Scaffold(
      backgroundColor: KagiColors.of(context).bg,
      body: SafeArea(
        child: Column(
          children: [
            KagiTopBar(
              title: '回復キー',
              onBack: () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: KagiScreen(
                children: code != null
                    ? [
                        SizedBox(height: space(2)),
                        RecoveryKeyCard(
                          code: code,
                          doneLabel: '控えました。設定に戻る',
                          intro: '新しい回復キーです。前のキーは使えません。\nこの画面を離れると二度と表示されません。',
                          onDone: () {
                            session.acknowledgeRecoveryCode();
                            Navigator.of(context).pop();
                          },
                        ),
                      ]
                    : [
                        SizedBox(height: space(2)),
                        KagiBanner(_error, kind: BannerKind.error),
                        KagiBanner(_info, kind: BannerKind.ok),
                        KagiCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const KagiSectionLabel('いまの状態'),
                              Text(
                                session.hasRecoveryKey
                                    ? '登録されています'
                                    : '登録されていません',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(
                                      color: session.hasRecoveryKey
                                          ? KagiColors.of(context).ok
                                          : KagiColors.of(context).warn,
                                    ),
                              ),
                              SizedBox(height: space(2)),
                              Text(
                                session.hasRecoveryKey
                                    ? '控えをなくしたら、作り直してください。発行したキーはここでも見られません。'
                                    : 'パスワードを忘れたときの備えです。作っておくと安心です。',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: space(2)),
                        KagiField(
                          label: '確認のためパスワードを入力',
                          hint: 'パスワード',
                          controller: _password,
                          obscure: true,
                          onChanged: (_) => setState(() {}),
                        ),
                        KagiButton(
                          label: _busy
                              ? '鍵を包んでいます…'
                              : (session.hasRecoveryKey ? '作り直す' : '回復キーを作る'),
                          busy: _busy,
                          onPressed: _busy || _password.text.isEmpty
                              ? null
                              : () => _run(
                                  () => session.regenerateRecoveryKey(
                                    _password.text,
                                  ),
                                ),
                        ),
                        if (session.hasRecoveryKey) ...[
                          SizedBox(height: space(3)),
                          KagiButton(
                            label: '預けるのをやめる',
                            variant: KagiButtonVariant.danger,
                            onPressed: _busy || _password.text.isEmpty
                                ? null
                                : () => _confirmRemove(session),
                          ),
                        ],
                        SizedBox(height: space(6)),
                        Text(
                          '包んだ鍵だけをサーバーに置くので、管理者は中身を開けません。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

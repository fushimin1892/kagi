library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../anon_id.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/recovery_key_card.dart';
import '../widgets/ui.dart';

class VerifyNoticeScreen extends StatefulWidget {
  const VerifyNoticeScreen({super.key});

  @override
  State<VerifyNoticeScreen> createState() => _VerifyNoticeScreenState();
}

class _VerifyNoticeScreenState extends State<VerifyNoticeScreen> {
  bool _busy = false;
  String? _info;
  String? _error;

  Future<void> _resend() async {
    final session = SessionScope.of(context);
    setState(() {
      _busy = true;
      _info = null;
      _error = null;
    });
    try {
      final res = await session.resendVerification(session.pendingEmail ?? '');
      if (mounted) {
        setState(
          () => _info = res['throttled'] == true
              ? '少し時間をおいてからもう一度お試しください。'
              : '確認メールを再送しました。',
        );
      }
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final email = session.pendingEmail ?? '';
    final devLink = session.devVerifyLink;
    final recoveryCode = session.recoveryCodeToShow;

    if (recoveryCode != null) {
      return KagiScreen(
        children: [
          SizedBox(height: space(6)),
          const KagiTitle(
            'まず回復キーを控えてください',
            subtitle: 'パスワードを忘れたときに、中身を取り戻せる唯一の手段です。',
          ),
          RecoveryKeyCard(
            code: recoveryCode,
            doneLabel: '控えました。次へ',
            onDone: session.acknowledgeRecoveryCode,
          ),
        ],
      );
    }

    // メールなし（ID）で登録したときは、確認メールは無い。ID を見せて、そのままログインへ
    if (session.pendingAnonymous) {
      return KagiScreen(
        children: [
          SizedBox(height: space(12)),
          const Center(child: KagiBadge(Icons.badge_outlined, size: 72)),
          SizedBox(height: space(6)),
          const KagiTitle('登録しました', subtitle: 'この ID とパスワードでログインします'),
          KagiCard(
            child: SelectableText(
              formatAnonId(email),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: KagiColors.of(context).text,
              ),
            ),
          ),
          KagiButton(
            label: 'ログインへ（ID は入力済み）',
            onPressed: () {
              session.loginPrefill = formatAnonId(email);
              session.goto(Stage.login);
            },
          ),
        ],
      );
    }

    return KagiScreen(
      children: [
        SizedBox(height: space(12)),
        const Center(
          child: KagiBadge(Icons.mark_email_unread_outlined, size: 72),
        ),
        SizedBox(height: space(6)),
        KagiTitle('メールを確認してください', subtitle: '$email 宛に確認メールを送りました'),
        KagiBanner(_info, kind: BannerKind.ok),
        KagiBanner(_error, kind: BannerKind.error),
        KagiCard(
          child: Text(
            'メールのリンクを開くと登録が完了します（24 時間有効）。\nそのあとログインしてください。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        if (devLink != null)
          KagiCard(
            borderColor: KagiColors.of(context).warn.withValues(alpha: 0.35),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '開発モード',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: KagiColors.of(context).warn),
                ),
                SizedBox(height: space(2)),
                Text(
                  'サーバーがメールを実送信しない設定です。確認リンクはこちら:',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                SizedBox(height: space(3)),
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(space(3)),
                  decoration: BoxDecoration(
                    color: KagiColors.of(context).panel2,
                    border: Border.all(color: KagiColors.of(context).line),
                    borderRadius: BorderRadius.circular(KagiRadius.sm),
                  ),
                  child: SelectableText(
                    devLink,
                    style: TextStyle(
                      fontSize: 11,
                      color: KagiColors.of(context).textDim,
                    ),
                  ),
                ),
                SizedBox(height: space(3)),
                KagiButton(
                  label: 'リンクをコピー',
                  variant: KagiButtonVariant.ghost,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: devLink));
                    if (context.mounted) setState(() => _info = 'リンクをコピーしました');
                  },
                ),
              ],
            ),
          ),
        SizedBox(height: space(3)),
        KagiButton(
          label: 'ログイン画面へ戻る',
          onPressed: () => session.goto(Stage.login),
        ),
        SizedBox(height: space(3)),
        KagiButton(
          label: '確認メールを再送',
          variant: KagiButtonVariant.quiet,
          onPressed: _resend,
          busy: _busy,
        ),
      ],
    );
  }
}

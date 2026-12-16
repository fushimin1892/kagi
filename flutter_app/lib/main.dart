library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';

import 'src/screens/app_shell.dart';
import 'src/screens/login_screen.dart';
import 'src/screens/pin_screen.dart';
import 'src/screens/recover_screen.dart';
import 'src/screens/register_screen.dart';
import 'src/screens/server_setup_screen.dart';
import 'src/screens/verify_notice_screen.dart';
import 'src/data.dart';
import 'src/safe_area_insets.dart';
import 'src/session.dart';
import 'src/theme.dart';
import 'src/theme_preference.dart';
import 'src/widgets/privacy_curtain.dart';
import 'src/widgets/ui.dart';

void main() {
  setUrlStrategy(null);
  runApp(const KagiApp());
}

class KagiApp extends StatefulWidget {
  const KagiApp({super.key});

  @override
  State<KagiApp> createState() => _KagiAppState();
}

class _KagiAppState extends State<KagiApp> {
  final _session = SessionController();
  final _appearance = ThemeController();
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    _session.addListener(_closeOverlaysWhenLocked);
    unawaited(_appearance.restore());
  }

  void _closeOverlaysWhenLocked() {
    if (_session.stage == Stage.ready) return;
    final nav = _navigator.currentState;
    if (nav != null && nav.canPop()) nav.popUntil((route) => route.isFirst);
  }

  @override
  void dispose() {
    _session.removeListener(_closeOverlaysWhenLocked);
    _session.dispose();
    _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appearance,
      builder: (context, _) => MaterialApp(
        title: 'Kagi',
        debugShowCheckedModeBanner: false,
        theme: buildKagiTheme(brightness: Brightness.light),
        darkTheme: buildKagiTheme(),
        themeMode: _appearance.mode,
        navigatorKey: _navigator,
        builder: (context, child) => ThemePreferenceScope(
          controller: _appearance,
          child: SessionScope(
            notifier: _session,
            child: DataProvider(
              // iPhone のホーム画面から開いたときだけ、画面下のバーの分の余白を渡す（PhoneFrame より外側）
              child: WebSafeArea(
                child: PrivacyCurtain(
                  child: PhoneFrame(child: child ?? const SizedBox.shrink()),
                ),
              ),
            ),
          ),
        ),
        home: const PopScope(canPop: !kIsWeb, child: _Router()),
      ),
    );
  }
}

class _Router extends StatelessWidget {
  const _Router();

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);

    switch (session.stage) {
      case Stage.boot:
        if (session.torFailed) {
          return Scaffold(
            backgroundColor: KagiColors.of(context).bg,
            body: SafeArea(
              // 詳しい状態を開くと長くなるので、はみ出すときは流せるようにする
              child: Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(space(6)),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const KagiTitle(
                        'Tor につながりませんでした',
                        subtitle: '電波の良い所で、もう一度お試しください。',
                      ),
                      KagiButton(label: 'もう一度', onPressed: session.retryTor),
                      SizedBox(height: space(3)),
                      KagiButton(
                        label: '今回は Tor を使わずにつなぐ',
                        variant: KagiButtonVariant.quiet,
                        onPressed: session.skipTorOnce,
                      ),
                      SizedBox(height: space(2)),
                      Text(
                        'Tor を使わないと、サーバーと回線業者にこの端末の IP アドレスが伝わります。',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      // どこで止まったか（問い合わせのときに、この画面の写真を送ってもらう）
                      if (session.torDiagnostics != null) ...[
                        SizedBox(height: space(4)),
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(
                            '詳しい状態（問い合わせ用）',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          children: [
                            SelectableText(
                              session.torDiagnostics!,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(fontFamily: 'monospace'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return Scaffold(
          backgroundColor: KagiColors.of(context).bg,
          body: Center(
            child: KagiLoading(label: session.bootMessage ?? '鍵を確認しています…'),
          ),
        );
      case Stage.server:
        return const ServerSetupScreen();
      case Stage.login:
        return const LoginScreen();
      case Stage.register:
        return const RegisterScreen();
      case Stage.verify:
        return const VerifyNoticeScreen();
      case Stage.recover:
        return const RecoverScreen();
      case Stage.pinSetup:
        return const PinSetupScreen();
      case Stage.pinEntry:
        return const PinEntryScreen();
      case Stage.ready:
        return const AppShell();
    }
  }
}

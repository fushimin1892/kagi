library;

// ブラウザ版を、ふつうのブラウザ（Tor を使わない）で開いている人への案内。
// Tor Browser で .onion のアドレスを開けば、IP アドレスもサーバーに届かない（アプリ版は最初から Tor を通る）

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../tls_roots.dart';
import 'ui.dart';

/// ブラウザ版で、.onion ではない所から開いているか
bool get showOnionHint =>
    kIsWeb && !Uri.base.host.toLowerCase().endsWith('.onion');

/// .onion で開くときのアドレス
String get onionAppUrl => 'http://$kagiOnionHost/app/';

class OnionHint extends StatefulWidget {
  const OnionHint({super.key});

  @override
  State<OnionHint> createState() => _OnionHintState();
}

class _OnionHintState extends State<OnionHint> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    if (!showOnionHint) return const SizedBox.shrink();
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    return Container(
      margin: EdgeInsets.only(top: space(4)),
      padding: EdgeInsets.all(space(4)),
      decoration: BoxDecoration(
        color: c.panel,
        border: Border.all(color: KagiHues.purple.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(KagiRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('IP アドレスも隠すには', style: text.titleSmall),
          SizedBox(height: space(1)),
          Text(
            'Tor Browser で下のアドレスを開くと、この端末の IP アドレスもサーバーに届きません。'
            '（アプリ版は、最初から Tor を通ります）',
            style: text.bodySmall,
          ),
          SizedBox(height: space(2)),
          SelectableText(
            onionAppUrl,
            style: text.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: c.text,
            ),
          ),
          SizedBox(height: space(2)),
          KagiButton(
            label: _copied ? 'コピーしました' : 'アドレスをコピー',
            variant: KagiButtonVariant.ghost,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: onionAppUrl));
              if (mounted) setState(() => _copied = true);
            },
          ),
        ],
      ),
    );
  }
}

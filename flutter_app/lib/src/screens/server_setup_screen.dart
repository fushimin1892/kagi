library;

import 'package:flutter/material.dart';

import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';

class ServerSetupScreen extends StatefulWidget {
  const ServerSetupScreen({super.key});

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _info;
  bool _primed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_primed) return;
    _primed = true;
    final session = SessionScope.of(context);
    _controller.text = session.server;
    _error = session.bootError;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final url = await SessionScope.of(context)
          .connectServer(_controller.text);
      if (mounted) setState(() => _info = '$url に接続しました');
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
        SizedBox(height: space(6)),
        Center(
          child: Column(
            children: [
              const KagiBadge(Icons.lock_outline, size: 64),
              SizedBox(height: space(4)),
              Text('Kagi', style: Theme.of(context).textTheme.displayLarge),
              SizedBox(height: space(1)),
              Text(
                '自分だけのメモ・予定・動画',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
        SizedBox(height: space(8)),
        const KagiTitle('サーバーに接続'),
        KagiBanner(_error, kind: BannerKind.error),
        KagiBanner(_info, kind: BannerKind.ok),
        KagiField(
          label: 'サーバーのアドレス',
          hint: '192.168.3.77:8787',
          helper: 'このパソコンで見ているなら localhost:8787 と入力します',
          controller: _controller,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _connect(),
          autofocus: true,
        ),
        KagiButton(label: '接続する', onPressed: _connect, busy: _busy),
        SizedBox(height: space(6)),
        KagiCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('つなぎ方', style: Theme.of(context).textTheme.titleMedium),
              SizedBox(height: space(2)),
              Text(
                '上のうすい文字は「入力例」です。枠の中は空なので、実際の値を入れてください。\n\n'
                '● このパソコンのブラウザで見ている場合\n'
                '　　localhost:8787\n\n'
                '● スマホから使う場合\n'
                '　　パソコンの IP アドレスに :8787 を付けたもの\n'
                '　　（例 172.16.0.5:8787 / 同じ Wi-Fi に繋いでおくこと）\n\n'
                'IP アドレスは、server フォルダで node index.js を\n'
                '実行すると画面に一覧で出ます。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

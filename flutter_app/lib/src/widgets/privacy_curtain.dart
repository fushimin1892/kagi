library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../theme.dart';

/// アプリの切り替え画面や、ほかのアプリに移っている間は、中身をぼかして鍵の印を出す。
/// Android も iPhone も同じ（ブラウザ版はタブの中なので使わない）
class PrivacyCurtain extends StatefulWidget {
  const PrivacyCurtain({super.key, required this.child});

  final Widget child;

  @override
  State<PrivacyCurtain> createState() => _PrivacyCurtainState();
}

class _PrivacyCurtainState extends State<PrivacyCurtain>
    with WidgetsBindingObserver {
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hide = state != AppLifecycleState.resumed;
    if (hide != _hidden) setState(() => _hidden = hide);
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return widget.child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (_hidden)
          Positioned.fill(
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                child: ColoredBox(
                  color: KagiColors.of(context).bg.withValues(alpha: 0.55),
                  child: Center(
                    child: Icon(
                      Icons.lock_outline,
                      size: 56,
                      color: KagiColors.of(context).textDim,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

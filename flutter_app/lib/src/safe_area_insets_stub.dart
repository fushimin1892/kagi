import 'package:flutter/widgets.dart';

/// Android / iOS のアプリでは、OS がセーフエリアを MediaQuery に入れてくれるので何もしない。
class WebSafeArea extends StatelessWidget {
  const WebSafeArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

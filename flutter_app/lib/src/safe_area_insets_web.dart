import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// iPhone でホーム画面に追加して開いたとき（全画面）は、Safari と違って画面下のバー
/// （ホームインジケーター）の分の余白が無く、下のタブが画面の端まで下がる。
/// web/index.html がそのときだけ余白を測って window.__kagiSafeArea に置くので、
/// それを MediaQuery の余白として渡す。Safari で開いたときやパソコンでは 0 なので何も変わらない。
class WebSafeArea extends StatefulWidget {
  const WebSafeArea({super.key, required this.child});

  final Widget child;

  @override
  State<WebSafeArea> createState() => _WebSafeAreaState();
}

class _WebSafeAreaState extends State<WebSafeArea> {
  static const _event = 'kagi-safe-area';

  EdgeInsets _insets = _read();
  late final JSFunction _listener = _onChange.toJS;

  static double _num(JSObject box, String key) {
    final value = box.getProperty<JSAny?>(key.toJS);
    if (value == null || !value.isA<JSNumber>()) return 0;
    final n = (value as JSNumber).toDartDouble;
    return n.isFinite && n > 0 ? n : 0;
  }

  static EdgeInsets _read() {
    try {
      final box = (web.window as JSObject).getProperty<JSAny?>(
        '__kagiSafeArea'.toJS,
      );
      if (box == null || !box.isA<JSObject>()) return EdgeInsets.zero;
      final o = box as JSObject;
      return EdgeInsets.fromLTRB(
        _num(o, 'left'),
        _num(o, 'top'),
        _num(o, 'right'),
        _num(o, 'bottom'),
      );
    } catch (_) {
      return EdgeInsets.zero;
    }
  }

  void _onChange(web.Event _) {
    final next = _read();
    if (next != _insets && mounted) setState(() => _insets = next);
  }

  @override
  void initState() {
    super.initState();
    web.window.addEventListener(_event, _listener);
  }

  @override
  void dispose() {
    web.window.removeEventListener(_event, _listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_insets == EdgeInsets.zero) return widget.child;
    final media = MediaQuery.of(context);
    EdgeInsets widest(EdgeInsets a) => EdgeInsets.fromLTRB(
      math.max(a.left, _insets.left),
      math.max(a.top, _insets.top),
      math.max(a.right, _insets.right),
      math.max(a.bottom, _insets.bottom),
    );
    final view = widest(media.viewPadding);
    // キーボードが出ている間は、下の余白をキーボードの分だけ減らす（ネイティブと同じ扱い）
    final padding = widest(media.padding)
        .copyWith(bottom: math.max(0.0, view.bottom - media.viewInsets.bottom));
    return MediaQuery(
      data: media.copyWith(padding: padding, viewPadding: view),
      child: widget.child,
    );
  }
}

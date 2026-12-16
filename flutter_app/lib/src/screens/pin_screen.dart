library;

import 'package:flutter/material.dart';

import '../session.dart';
import '../widgets/pin_pad.dart';
import '../widgets/ui.dart';

class PinSetupScreen extends StatefulWidget {
  const PinSetupScreen({super.key});

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FocusManager.instance.primaryFocus?.unfocus(),
    );
  }

  int _step = 1;
  String _first = '';
  String _value = '';
  bool _busy = false;
  String? _error;

  Future<void> _submit([String? candidate]) async {
    final pin = candidate ?? _value;
    if (pin.length < pinMin || _busy) return;

    if (_step == 1) {
      setState(() {
        _first = pin;
        _value = '';
        _error = null;
        _step = 2;
      });
      return;
    }

    if (pin != _first) {
      setState(() {
        _error = 'PIN が一致しません。最初から入力してください。';
        _first = '';
        _value = '';
        _step = 1;
      });
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.of(context).setupPin(pin);
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _busy = false;
          _value = '';
          _first = '';
          _step = 1;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return KagiScreen(
      scroll: false,
      children: [
        Expanded(
          child: PinCardLayout(
            title: _step == 1 ? 'PIN を決めてください' : 'もう一度入力',
            subtitle: _step == 1
                ? (session.pinNotice ??
                      '次回からは PIN だけでホームを開けます（$pinMin〜$pinMax 桁）')
                : '確認のため、同じ PIN をもう一度入力してください',
            error: _error,
            busyText: _busy ? '鍵を包んでいます…' : null,
            content: [
              PinDots(filled: _value.length, error: _error != null),
              const SizedBox(height: 12),
              PinPad(
                disabled: _busy,
                value: _value,
                onChanged: (v) => setState(() {
                  _value = v;
                  _error = null;
                }),
                onFilled: _submit,
                submitLabel: _step == 1 ? '次へ' : 'PIN を登録',
                onSubmit: () => _submit(),
              ),
            ],
            footer: [
              PinLink(
                label: 'ログイン画面へ戻る',
                onPressed: () => session.logout(forgetPin: true),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class PinEntryScreen extends StatefulWidget {
  const PinEntryScreen({super.key});

  @override
  State<PinEntryScreen> createState() => _PinEntryScreenState();
}

class _PinEntryScreenState extends State<PinEntryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FocusManager.instance.primaryFocus?.unfocus(),
    );
  }

  String _value = '';
  bool _busy = false;
  String? _error;

  // Face ID・指紋で解除する。ブラウザはボタンを押した直後でないと Face ID を出さないので、
  // 押されたらすぐ（間に待ちを挟まずに）呼ぶ
  Future<void> _unlockWithBio() async {
    if (_busy) return;
    final unlocking = SessionScope.of(context).unlockWithBio();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await unlocking;
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _busy = false;
        });
      }
    }
  }

  Future<void> _submit([String? candidate]) async {
    final pin = candidate ?? _value;
    if (pin.length < pinMinLegacy || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.of(context).unlockWithPin(pin);
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _value = '';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return KagiScreen(
      scroll: false,
      children: [
        Expanded(
          child: PinCardLayout(
            title: 'PIN を入力',
            subtitle: 'この端末に設定した PIN で入ります。',
            error: _error,
            busyText: _busy ? '鍵を取り出しています…' : null,
            content: [
              PinDots(filled: _value.length, error: _error != null),
              const SizedBox(height: 12),
              PinPad(
                disabled: _busy,
                value: _value,
                onChanged: (v) {
                  setState(() {
                    _value = v;
                    _error = null;
                  });
                  session.prewarmPin(v);
                },
                onFilled: _submit,
                // 以前に決めた 4〜5 桁の PIN でも開けるように（開いたら 6 桁以上に決め直してもらう）
                minLength: pinMinLegacy,
                submitLabel: '入る',
                onSubmit: () => _submit(),
              ),
            ],
            footer: [
              if (session.bioEnabled && session.bioSupported)
                PinLink(
                  label: '${session.bioLabel} で入る',
                  onPressed: _unlockWithBio,
                ),
              PinLink(label: 'パスワードで入る', onPressed: () => session.logout()),
            ],
          ),
        ),
      ],
    );
  }
}

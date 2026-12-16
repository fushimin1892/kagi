library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'theme_preference_native.dart'
    if (dart.library.js_interop) 'theme_preference_web.dart'
    as store;

class ThemeController extends ChangeNotifier {
  ThemeController({
    Future<String?> Function()? readPreference,
    Future<void> Function(String)? writePreference,
  }) : _read = readPreference ?? store.readThemePreference,
       _write = writePreference ?? store.writeThemePreference;

  final Future<String?> Function() _read;
  final Future<void> Function(String) _write;
  ThemeMode _mode = ThemeMode.system;
  Future<void> _pendingWrite = Future.value();
  int _revision = 0;
  bool _disposed = false;

  ThemeMode get mode => _mode;

  Future<void> restore() async {
    final revision = _revision;
    try {
      final saved = await _read();
      if (_disposed || revision != _revision) return;
      _mode = ThemeMode.values.firstWhere(
        (mode) => mode.name == saved,
        orElse: () => ThemeMode.system,
      );
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setMode(ThemeMode mode) {
    _revision++;
    _mode = mode;
    notifyListeners();
    final write = _pendingWrite.then((_) => _write(mode.name));
    _pendingWrite = write.catchError((Object _) {});
    return write;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class ThemePreferenceScope extends InheritedNotifier<ThemeController> {
  const ThemePreferenceScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ThemePreferenceScope>()!
      .notifier!;
}

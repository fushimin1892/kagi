library;

import 'package:web/web.dart' as web;

Future<String?> readThemePreference() async =>
    web.window.localStorage.getItem('kagi.theme');

Future<void> writeThemePreference(String mode) async {
  web.window.localStorage.setItem('kagi.theme', mode);
  web.document.documentElement?.setAttribute('data-theme', mode);
}

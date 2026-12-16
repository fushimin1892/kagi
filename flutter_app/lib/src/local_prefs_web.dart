library;

import 'package:web/web.dart' as web;

Future<String?> readLocalPref(String key) async =>
    web.window.localStorage.getItem(key);

Future<void> writeLocalPref(String key, String? value) async {
  if (value == null) {
    web.window.localStorage.removeItem(key);
  } else {
    web.window.localStorage.setItem(key, value);
  }
}

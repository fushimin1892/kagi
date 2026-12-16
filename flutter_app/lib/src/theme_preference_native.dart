library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _storage = FlutterSecureStorage();
const _key = 'kagi.theme';

Future<String?> readThemePreference() => _storage.read(key: _key);

Future<void> writeThemePreference(String mode) =>
    _storage.write(key: _key, value: mode);

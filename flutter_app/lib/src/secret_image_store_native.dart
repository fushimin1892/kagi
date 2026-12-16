library;

import 'dart:io';

import 'storage.dart';

final _safe = RegExp(r'[^A-Za-z0-9_-]');

File? _file(String user, String id) {
  final dir = KagiStorage.secretImageDirectory(user.replaceAll(_safe, '_'));
  if (dir == null) return null;
  return File(
    '${dir.path}${Platform.pathSeparator}${id.replaceAll(_safe, '_')}.enc',
  );
}

Future<void> putSecretImage(String user, String id, String value) async {
  final f = _file(user, id);
  if (f == null) throw StateError('画像を置く場所がありません');
  final tmp = File('${f.path}.tmp');
  await tmp.writeAsString(value, flush: true);
  await tmp.rename(f.path);
}

Future<String?> getSecretImage(String user, String id) async {
  final f = _file(user, id);
  if (f == null || !f.existsSync()) return null;
  return f.readAsString();
}

Future<void> deleteSecretImage(String user, String id) async {
  final f = _file(user, id);
  try {
    if (f != null && f.existsSync()) await f.delete();
  } catch (_) {}
}

Future<void> clearSecretImages(String user) async {
  final dir = KagiStorage.secretImageDirectory(user.replaceAll(_safe, '_'));
  try {
    if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
  } catch (_) {}
}

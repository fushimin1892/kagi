library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const _dbName = 'kagi-secret';
const _storeName = 'img';
Future<web.IDBDatabase>? _opening;

Future<void> _wait(web.IDBRequest req) {
  final done = Completer<void>();
  req.onsuccess = ((web.Event _) => done.complete()).toJS;
  req.onerror = ((web.Event _) => done.completeError(
    StateError('ブラウザに画像を保存できませんでした'),
  )).toJS;
  return done.future;
}

Future<web.IDBDatabase> _db() => _opening ??= () async {
  final req = web.window.indexedDB.open(_dbName, 1);
  req.onupgradeneeded = ((web.Event _) {
    (req.result as web.IDBDatabase).createObjectStore(_storeName);
  }).toJS;
  await _wait(req);
  return req.result as web.IDBDatabase;
}();

Future<web.IDBObjectStore> _store(bool write) async => (await _db())
    .transaction(_storeName.toJS, write ? 'readwrite' : 'readonly')
    .objectStore(_storeName);

String _key(String user, String id) => '$user|$id';

Future<void> putSecretImage(String user, String id, String value) async {
  await _wait((await _store(true)).put(value.toJS, _key(user, id).toJS));
}

Future<String?> getSecretImage(String user, String id) async {
  final req = (await _store(false)).get(_key(user, id).toJS);
  await _wait(req);
  final v = req.result;
  return v == null ? null : (v as JSString).toDart;
}

Future<void> deleteSecretImage(String user, String id) async {
  try {
    await _wait((await _store(true)).delete(_key(user, id).toJS));
  } catch (_) {}
}

Future<void> clearSecretImages(String user) async {
  try {
    final range = web.IDBKeyRange.bound('$user|'.toJS, '$user|￿'.toJS);
    await _wait((await _store(true)).delete(range));
  } catch (_) {}
}

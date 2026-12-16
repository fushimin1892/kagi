import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// ブラウザ版の Argon2id。Dart を JavaScript に直した版では 64 ビットの計算がとても遅い
/// （古い iPhone は WebAssembly 版が動かず JavaScript 版になる）ので、
/// WebAssembly で書かれた hash-wasm（MIT、npm の hash-wasm 4.12.0 をそのまま同梱）を使う。
/// 読み込むのは、パスワードから鍵を作るときだけ
const _script = 'vendor/hash-wasm-argon2.umd.min.js';

Future<void>? _loading;

Future<void> _load() {
  if (globalContext.has('hashwasm')) return Future.value();
  return _loading ??= () {
    final done = Completer<void>();
    final el = web.HTMLScriptElement()..src = _script;
    el.onload = ((web.Event _) => done.complete()).toJS;
    el.onerror = ((web.Event _) {
      _loading = null;
      done.completeError(StateError('鍵を作る部品を読み込めませんでした。通信できる状態で、もう一度お試しください。'));
    }).toJS;
    web.document.head!.appendChild(el);
    return done.future;
  }();
}

Future<Uint8List> platformArgon2id({
  required List<int> password,
  required List<int> salt,
  required int memoryKiB,
  required int iterations,
  required int parallelism,
}) async {
  await _load();
  final hw = globalContext.getProperty<JSObject>('hashwasm'.toJS);
  final options = JSObject()
    ..setProperty('password'.toJS, Uint8List.fromList(password).toJS)
    ..setProperty('salt'.toJS, Uint8List.fromList(salt).toJS)
    ..setProperty('parallelism'.toJS, parallelism.toJS)
    ..setProperty('iterations'.toJS, iterations.toJS)
    ..setProperty('memorySize'.toJS, memoryKiB.toJS)
    ..setProperty('hashLength'.toJS, 32.toJS)
    ..setProperty('outputType'.toJS, 'binary'.toJS);
  final promise = hw.callMethod<JSPromise<JSUint8Array>>(
    'argon2id'.toJS,
    options,
  );
  final out = await promise.toDart;
  return Uint8List.fromList(out.toDart);
}

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// ブラウザの PBKDF2（Web Crypto）を直接呼ぶ。
/// cryptography パッケージの BrowserPbkdf2 は WebAssembly 版で止まってしまう（ログインと PIN の解除が固まる）ため
Future<Uint8List>? platformPbkdf2(
  List<int> password,
  List<int> salt,
  int iterations,
) {
  if (!web.window.isSecureContext) return null;
  return _derive(password, salt, iterations);
}

Future<Uint8List> _derive(
  List<int> password,
  List<int> salt,
  int iterations,
) async {
  final subtle = web.window.crypto.subtle;
  final key = await subtle
      .importKey(
        'raw',
        Uint8List.fromList(password).toJS,
        'PBKDF2'.toJS,
        false,
        ['deriveBits'.toJS].toJS,
      )
      .toDart;
  final params = JSObject()
    ..setProperty('name'.toJS, 'PBKDF2'.toJS)
    ..setProperty('hash'.toJS, 'SHA-256'.toJS)
    ..setProperty('salt'.toJS, Uint8List.fromList(salt).toJS)
    ..setProperty('iterations'.toJS, iterations.toJS);
  final bits = await subtle.deriveBits(params, key, 256).toDart;
  return Uint8List.fromList(bits.toDart.asUint8List());
}

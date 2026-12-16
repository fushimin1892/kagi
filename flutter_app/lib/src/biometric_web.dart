import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'api.dart';
import 'biometric_stub.dart' show BioEnrollment;

export 'biometric_stub.dart' show BioEnrollment;

// web/kagi-passkey.js が用意する window.kagiPasskey を使う
JSObject? get _passkey {
  final win = web.window as JSObject;
  return win.has('kagiPasskey') ? win['kagiPasskey'] as JSObject : null;
}

String biometricLabel() {
  final ua = web.window.navigator.userAgent;
  return RegExp('iPhone|iPad|Macintosh').hasMatch(ua) ? 'Face ID' : '指紋・顔認証';
}

Future<bool> biometricSupported() async {
  final pk = _passkey;
  if (pk == null) return false;
  try {
    return (await pk.callMethod<JSPromise<JSBoolean>>('supported'.toJS).toDart)
        .toDart;
  } catch (_) {
    return false;
  }
}

ApiException _explain(Object err) {
  final text = '$err';
  if (text.contains('NotAllowedError') || text.contains('AbortError')) {
    return ApiException(0, 'bio_cancelled', '${biometricLabel()} が取り消されました');
  }
  if (text.contains('NotSupportedError') || text.contains('対応していません')) {
    return ApiException(
      0,
      'bio_unsupported',
      'この端末・ブラウザは ${biometricLabel()} でのロック解除に対応していません',
    );
  }
  return ApiException(
    0,
    'bio_failed',
    '${biometricLabel()} で確かめられませんでした（$text）',
  );
}

/// ブラウザ版は秘密を自分では作らず、パスキーから取り出す（newSecret は使わない）
Future<BioEnrollment> biometricEnroll(Uint8List newSecret) async {
  final pk = _passkey;
  if (pk == null) throw _explain('NotSupportedError');
  try {
    final r = await pk.callMethod<JSPromise<JSObject>>('enroll'.toJS).toDart;
    final secret = (r['secret'] as JSString).toDart;
    return BioEnrollment(
      credentialId: (r['id'] as JSString).toDart,
      salt: (r['salt'] as JSString).toDart,
      sealedSecret: '',
      secret: secret.isEmpty ? null : base64Decode(secret),
    );
  } catch (err) {
    throw _explain(err);
  }
}

Future<Uint8List> biometricSecret({
  required String credentialId,
  required String salt,
  required String sealedSecret,
}) async {
  final pk = _passkey;
  if (pk == null) throw _explain('NotSupportedError');
  try {
    final r = await pk
        .callMethod<JSPromise<JSString>>(
          'unlock'.toJS,
          credentialId.toJS,
          salt.toJS,
        )
        .toDart;
    return base64Decode(r.toDart);
  } catch (err) {
    throw _explain(err);
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'api.dart';
import 'biometric_stub.dart' show BioEnrollment;

export 'biometric_stub.dart' show BioEnrollment;

const _channel = MethodChannel('kagi/biometric');

String biometricLabel() => Platform.isIOS ? 'Face ID' : '指紋・顔認証';

Future<bool> biometricSupported() async {
  if (!Platform.isAndroid && !Platform.isIOS) return false;
  try {
    return await _channel.invokeMethod<bool>('available') ?? false;
  } catch (_) {
    return false;
  }
}

ApiException _explain(PlatformException err) {
  switch (err.code) {
    case 'cancelled':
      return ApiException(0, 'bio_cancelled', '${biometricLabel()} が取り消されました');
    case 'invalidated':
      return ApiException(
        0,
        'bio_invalidated',
        '端末の指紋・顔の登録が変わったため、${biometricLabel()} は使えなくなりました。PIN で解除してから設定し直してください。',
      );
    default:
      return ApiException(
        0,
        'bio_failed',
        '${biometricLabel()} で確かめられませんでした（${err.message ?? err.code}）',
      );
  }
}

/// 秘密（newSecret）を、指紋・顔認証が通ったときだけ使える Keystore の鍵で暗号化して預ける
Future<BioEnrollment> biometricEnroll(Uint8List newSecret) async {
  try {
    final sealed = await _channel.invokeMethod<String>('enroll', {
      'secret': base64Encode(newSecret),
    });
    if (sealed == null || sealed.isEmpty) {
      throw PlatformException(code: 'failed');
    }
    return BioEnrollment(
      credentialId: '',
      salt: '',
      sealedSecret: sealed,
      secret: newSecret,
    );
  } on PlatformException catch (err) {
    throw _explain(err);
  }
}

Future<Uint8List> biometricSecret({
  required String credentialId,
  required String salt,
  required String sealedSecret,
}) async {
  try {
    final secret = await _channel.invokeMethod<String>('unlock', {
      'sealed': sealedSecret,
    });
    if (secret == null) throw PlatformException(code: 'failed');
    return base64Decode(secret);
  } on PlatformException catch (err) {
    throw _explain(err);
  }
}

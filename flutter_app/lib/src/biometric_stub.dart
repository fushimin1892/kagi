import 'dart:typed_data';

class BioEnrollment {
  const BioEnrollment({
    required this.credentialId,
    required this.salt,
    required this.sealedSecret,
    this.secret,
  });

  final String credentialId;
  final String salt;
  final String sealedSecret;

  /// 登録の時点で取り出せた秘密（取り出せなかったときは null。もう一度確かめて取る）
  final Uint8List? secret;
}

String biometricLabel() => 'Face ID・指紋';

Future<bool> biometricSupported() async => false;

Future<BioEnrollment> biometricEnroll(Uint8List newSecret) =>
    throw UnsupportedError('この端末は対応していません');

Future<Uint8List> biometricSecret({
  required String credentialId,
  required String salt,
  required String sealedSecret,
}) => throw UnsupportedError('この端末は対応していません');

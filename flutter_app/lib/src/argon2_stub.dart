import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Android など（ネイティブ）の Argon2id。Dart のまま十分に速い（64MiB・3 回で 1 秒前後）
Future<Uint8List> platformArgon2id({
  required List<int> password,
  required List<int> salt,
  required int memoryKiB,
  required int iterations,
  required int parallelism,
}) async {
  final algorithm = Argon2id(
    parallelism: parallelism,
    memory: memoryKiB,
    iterations: iterations,
    hashLength: 32,
  );
  final key = await algorithm.deriveKey(
    secretKey: SecretKey(password),
    nonce: salt,
  );
  return Uint8List.fromList(await key.extractBytes());
}

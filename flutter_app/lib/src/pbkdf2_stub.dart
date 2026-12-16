import 'dart:typed_data';

/// ブラウザ以外では null を返し、cryptography パッケージの実装を使う
Future<Uint8List>? platformPbkdf2(
  List<int> password,
  List<int> salt,
  int iterations,
) => null;

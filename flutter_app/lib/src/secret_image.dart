library;

// シークレットチャットで送る画像の下ごしらえ。
// 写真を小さくして JPEG に作り直す。作り直すので、撮影場所（GPS）や機種などの情報（EXIF）は残らない。
// 向き（縦・横）の情報だけは、画素を回して反映してから捨てる

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// 送れる画像の大きさの上限（作り直した後の JPEG）
/// （secret_chat.dart の、画像を分けて送る回数 × 1 回の大きさ = 20 × 30KB にちょうど収まる）
const int maxSecretImageBytes = 600 * 1024;
const int _maxSide = 1280;

class SecretImageError implements Exception {
  const SecretImageError(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<Uint8List> prepareSecretImage(Uint8List bytes) async {
  final out = await compute(_prepare, bytes);
  if (out == null) {
    throw const SecretImageError('この画像は読み込めませんでした（JPEG・PNG・GIF・WebP が送れます）');
  }
  if (out.length > maxSecretImageBytes) {
    throw const SecretImageError('画像が大きすぎて送れません');
  }
  return out;
}

Uint8List? _prepare(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  var image = img.bakeOrientation(decoded);
  // 撮影場所などの情報を、作り直す JPEG に持ち込まない
  image.exif = img.ExifData();
  if (image.width > _maxSide || image.height > _maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: _maxSide)
        : img.copyResize(image, height: _maxSide);
  }
  Uint8List out = img.encodeJpg(image, quality: 72);
  for (final q in [58, 45]) {
    if (out.length <= maxSecretImageBytes) break;
    out = img.encodeJpg(image, quality: q);
  }
  while (out.length > maxSecretImageBytes && image.width > 320) {
    image = img.copyResize(image, width: image.width * 3 ~/ 4);
    out = img.encodeJpg(image, quality: 45);
  }
  return out;
}

import 'dart:typed_data';

String createBlobUrl(List<Uint8List> parts, String mimeType) =>
    throw UnsupportedError('Blob はブラウザ版でだけ使えます');

void revokeBlobUrl(String url) {}

String rememberLocalBlob(Object blob) => throw UnsupportedError('ブラウザ版でだけ使えます');

void forgetLocalBlob(String url) {}

class LocalPickedFile {
  const LocalPickedFile(this.url, this.name, this.size, this.mimeType);
  final String url;
  final String name;
  final int size;
  final String mimeType;
}

Future<List<LocalPickedFile>> pickLocalVideos() =>
    throw UnsupportedError('ブラウザ版でだけ使えます');

Future<Object> openLocalFile(String url) =>
    throw UnsupportedError('ブラウザ版でだけ使えます');

Future<Uint8List> readFileSlice(Object file, int start, int end) =>
    throw UnsupportedError('ブラウザ版でだけ使えます');

Future<Object?> keepScreenOn() async => null;

Future<String?> startSwStream({
  required String id,
  required String dataUrl,
  String? fallbackUrl,
  required Map<String, String> headers,
  required Uint8List keyRaw,
  required Uint8List nonce,
  required int totalSize,
  required int chunkSize,
  required int chunks,
  required String mimeType,
  String? cacheKey,
}) async => null;

Future<void> stopSwStream(String id) async {}

Future<void> stopAllSwStreams() async {}

Future<void> releaseScreen(Object? lock) async {}

Future<int> swCachedChunks(String cacheKey, int chunks) async => 0;

Future<bool> swPrefetchAll(String id) async => false;

Future<void> swClearCache([String? cacheKey]) async {}

Future<bool> swPrepare() async => false;

void swStoreCipher(String cacheKey, int index, Uint8List cipher) {}

Future<Uint8List?> makeVideoThumb(Object file) async => null;

Future<Uint8List?> captureVideoFrame() async => null;

Future<Uint8List?> makeVideoThumbFromUrl(String url) async => null;

void setPageBusy(bool busy) {}

Future<String> checkWebUpdate() async => 'error';

int webAppVersion() => 0;

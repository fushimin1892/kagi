import 'package:image_picker/image_picker.dart' show XFile;

import 'sanitized_video.dart';
import 'video_sanitizer_stub.dart'
    if (dart.library.io) 'video_sanitizer_io.dart'
    if (dart.library.js_interop) 'video_sanitizer_web.dart'
    as impl;

export 'sanitized_video.dart';

Future<SanitizedVideo> removeVideoMetadata({
  required String sourcePath,
  required String name,
  required int size,
  required String mimeType,
  required int? durationMs,
  XFile? sourceFile,
}) => impl.removeVideoMetadata(
  sourcePath: sourcePath,
  name: name,
  size: size,
  mimeType: mimeType,
  durationMs: durationMs,
  sourceFile: sourceFile,
);

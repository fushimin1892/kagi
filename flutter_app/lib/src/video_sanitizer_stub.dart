import 'package:image_picker/image_picker.dart' show XFile;

import 'api.dart';
import 'sanitized_video.dart';

Future<SanitizedVideo> removeVideoMetadata({
  required String sourcePath,
  required String name,
  required int size,
  required String mimeType,
  required int? durationMs,
  XFile? sourceFile,
}) async {
  throw ApiException(
    0,
    'video_sanitize_unsupported',
    'この端末では動画のメタデータ除去に対応していません。Android アプリまたは対応ブラウザをお使いください。',
  );
}

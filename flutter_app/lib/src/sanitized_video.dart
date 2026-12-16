import 'package:image_picker/image_picker.dart' show XFile;

class SanitizedVideo {
  const SanitizedVideo({
    required this.path,
    required this.name,
    required this.size,
    required this.mimeType,
    required this.durationMs,
    this.file,
    this.cleanup,
  });

  final String path;
  final String name;
  final int size;
  final String mimeType;
  final int? durationMs;
  final XFile? file;
  final Future<void> Function()? cleanup;
}

library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

const _channel = MethodChannel('kagi/thumbnail');

Future<Uint8List?> nativeVideoFrame(String source, {int maxSize = 320}) async {
  if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return null;
  try {
    final bytes = await _channel
        .invokeMethod<Uint8List>('frame', {
          'source': source,
          'maxSize': maxSize,
        })
        .timeout(const Duration(seconds: 60));
    return (bytes == null || bytes.isEmpty) ? null : bytes;
  } catch (_) {
    return null;
  }
}

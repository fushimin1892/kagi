import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

const _channel = MethodChannel('kagi/security');

Future<List<String>> androidRootIndicators() async {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS)) {
    return const [];
  }
  try {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'rootIndicators',
    );
    if (result?['suspected'] != true) {
      return const [];
    }
    return (result?['signals'] as List? ?? const [])
        .whereType<String>()
        .toList();
  } catch (_) {
    return const [];
  }
}

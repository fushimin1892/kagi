library;

export 'local_prefs_native.dart'
    if (dart.library.js_interop) 'local_prefs_web.dart';

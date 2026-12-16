// Face ID・指紋でのロック解除（端末ごとの実装）。ブラウザ版はパスキー、Android は Keystore + BiometricPrompt
export 'biometric_stub.dart'
    if (dart.library.js_interop) 'biometric_web.dart'
    if (dart.library.io) 'biometric_io.dart';

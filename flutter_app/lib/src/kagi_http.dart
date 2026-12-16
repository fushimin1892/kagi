library;

// サーバーとの通信に使う http のクライアント。
// 端末のアプリでは、Kagi のサーバーへの接続だけ、Let's Encrypt の証明書しか信用しない（証明書の固定）。
// ブラウザ版はブラウザの仕組みで通信するので、ふつうのクライアントを使う
export 'kagi_http_web.dart' if (dart.library.io) 'kagi_http_io.dart';

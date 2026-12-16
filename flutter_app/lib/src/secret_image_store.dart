library;

// シークレットチャットの画像の置き場所（中身はデータの鍵で暗号化したもの）。
// ブラウザは会話の記録と同じ小さな保存場所（約 5MB）では足りないので、大きな IndexedDB に置く。
// 端末のアプリは、アプリの中のファイルに置く
export 'secret_image_store_native.dart'
    if (dart.library.js_interop) 'secret_image_store_web.dart';

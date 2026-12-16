library;

// 回復キー・招待コード・ID・共有リンクなど、人に知られると困るものをコピーする。
// ・iPhone: 90 秒で自動的に消える形でコピーする（OS の機能。Mac などほかの機器にも渡さない）
// ・Android: 「機密」の印を付けてコピーし（Android 13 以降は貼り付けの案内に中身を出さない）、
//   90 秒後、まだ Kagi がコピーしたものが残っていれば消す（裏に回っていたら、戻ったときに消す）
// ・ブラウザ: 消すには貼り付けの許可が要るので、ふつうにコピーする

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('kagi/clipboard');

/// コピーしたものが消えるまでの秒数
const secretClipboardSeconds = 90;

bool get _native =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// コピーする。うまくいけば true
Future<bool> copySecret(String text) async {
  if (_native) {
    try {
      await _channel.invokeMethod<void>('copySecret', {
        'text': text,
        'seconds': secretClipboardSeconds,
      });
      return true;
    } catch (_) {
      // ネイティブ側が使えないときは、ふつうにコピーする
    }
  }
  try {
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  } catch (_) {
    return false;
  }
}

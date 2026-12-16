library;

// 「アプリを離れたらすぐロック」のときでも、Kagi 自身が開いた画面（動画・画像を選ぶ画面、Face ID・指紋、
// URL を開く、アプリの更新）から戻ってきたときはロックしない。その間だけ「外へ行っている」印を立てる

class LockGuard {
  const LockGuard._();

  static int _depth = 0;

  /// Kagi が開いた画面に行っている途中か
  static bool get active => _depth > 0;

  static Future<T> during<T>(Future<T> Function() task) async {
    _depth++;
    try {
      return await task();
    } finally {
      // 戻ってきた知らせ（resumed）は、処理が終わったあとに届くことがあるので、少し待ってから下ろす
      Future<void>.delayed(const Duration(seconds: 2), () => _depth--);
    }
  }
}

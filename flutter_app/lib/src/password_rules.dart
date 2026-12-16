// 新しく決めるパスワードの決まり（登録・変更・回復で共通）。
// データの鍵はパスワードから作るので、サーバーが乗っ取られたときに推測されにくいものだけを通す。
// サーバーはパスワードを受け取らないので、決まりはこの端末で確かめる。
// 決めたあとのログインには使わない（前の決まりで作ったパスワードもそのまま使える）

const int passwordMinLength = 12;

/// 決まりを満たさないときに出す説明
const String passwordRule =
    'パスワードは $passwordMinLength 文字以上で、英大文字・英小文字・数字・記号をすべて含めてください';

/// 入力欄に出す決まりの説明
const String passwordHint = '$passwordMinLength 文字以上・英大文字・英小文字・数字・記号をすべて含む';

// よく使われる言葉（数字や記号を足しただけのパスワードを断るのに使う）
const _common = [
  'password',
  'passwd',
  'qwerty',
  'qwertyuiop',
  'asdfgh',
  'zxcvbn',
  'iloveyou',
  'letmein',
  'welcome',
  'admin',
  'administrator',
  'login',
  'master',
  'secret',
  'monkey',
  'dragon',
  'sunshine',
  'princess',
  'football',
  'baseball',
  'soccer',
  'superman',
  'batman',
  'pokemon',
  'pikachu',
  'doraemon',
  'naruto',
  'sakura',
  'tokyo',
  'osaka',
  'nihon',
  'nippon',
  'japan',
  'kagi',
  'hello',
  'freedom',
  'shadow',
  'michael',
  'charlie',
  'jordan',
  'hunter',
  'flower',
  'summer',
  'winter',
  'spring',
  'autumn',
  'happy',
  'lucky',
  'angel',
  'love',
  'lovely',
  'ninja',
  'samurai',
  'anime',
  'manga',
  'computer',
  'internet',
  'google',
  'apple',
  'iphone',
  'android',
  'samsung',
  'starwars',
  'matrix',
  'killer',
  'trustno',
  'whatever',
  'cookie',
  'chocolate',
  'banana',
  'orange',
  'purple',
  'yellow',
  'silver',
  'golden',
  'diamond',
  'tiger',
  'lion',
  'bear',
  'eagle',
  'phoenix',
  'player',
  'gamer',
  'access',
  'default',
  'changeme',
  'temp',
  'test',
  'guest',
  'user',
  'abc',
  'abcd',
  'qazwsx',
  'zaq',
  'xsw',
  'aaa',
];

const _rows = [
  '0123456789',
  'abcdefghijklmnopqrstuvwxyz',
  'qwertyuiop',
  'asdfghjkl',
  'zxcvbnm',
  '1qaz2wsx3edc4rfv',
];

// 数字や記号を文字に見立てる書き換え（p@ssw0rd → password）
const _leet = {
  '0': 'o',
  '1': 'i',
  '3': 'e',
  '4': 'a',
  '5': 's',
  '7': 't',
  '8': 'b',
  '@': 'a',
  r'$': 's',
  '!': 'i',
  '|': 'l',
  '+': 't',
};

/// 4 文字以上の並び（1234・abcd・qwer など、逆順も）が、どこかに入っているか
bool _hasRun(String s) {
  for (var i = 0; i + 4 <= s.length; i++) {
    final part = s.substring(i, i + 4);
    for (final row in _rows) {
      if (row.contains(part) || row.split('').reversed.join().contains(part)) {
        return true;
      }
    }
  }
  return false;
}

/// よく使われる言葉を抜いたあと、自分で考えた文字がほとんど残らないか
bool _isCommonPlusDecoration(String password) {
  final words = [..._common]..sort((a, b) => b.length - a.length);
  for (final mapped in [
    password.toLowerCase(),
    password.toLowerCase().split('').map((ch) => _leet[ch] ?? ch).join(),
  ]) {
    var letters = mapped.replaceAll(RegExp('[^a-z]'), '');
    if (letters.isEmpty) return true;
    for (final w in words) {
      letters = letters.replaceAll(w, '');
    }
    if (letters.length < 4) return true;
  }
  return false;
}

/// 弱ければ理由を返す（問題なければ null）
String? passwordProblem(String password, {String email = ''}) {
  if (password.length < passwordMinLength) {
    return '$passwordRule（あと ${passwordMinLength - password.length} 文字）';
  }
  if (password.length > 256) return 'パスワードは 256 文字までにしてください';
  final lower = password.toLowerCase();
  if (RegExp(r'(.)\1\1').hasMatch(password) ||
      RegExp(r'(.{2,6})\1\1').hasMatch(lower)) {
    return '同じ文字や同じ並びを 3 回以上くり返さないでください';
  }
  if (password.split('').toSet().length < 8) {
    return '使っている文字の種類が少なすぎます。いろいろな文字を混ぜてください';
  }
  if (_hasRun(lower)) {
    return '「1234」「abcd」「qwer」のような 4 文字以上の並びは含めないでください';
  }
  final local = email.trim().toLowerCase().split('@').first;
  if (local.length >= 4 && lower.contains(local)) {
    return 'メールアドレスの一部を含めないでください';
  }
  if (_isCommonPlusDecoration(password)) {
    return 'よく使われる言葉に数字や記号を足しただけのパスワードは、すぐに当てられます。'
        '自分だけの言葉を組み合わせてください';
  }
  final missing = [
    if (!RegExp('[A-Z]').hasMatch(password)) '英大文字',
    if (!RegExp('[a-z]').hasMatch(password)) '英小文字',
    if (!RegExp(r'\d').hasMatch(password)) '数字',
    if (!RegExp(r'[^a-zA-Z0-9]').hasMatch(password)) '記号',
  ];
  if (missing.isNotEmpty) return '$passwordRule（足りないもの: ${missing.join('・')}）';
  return null;
}

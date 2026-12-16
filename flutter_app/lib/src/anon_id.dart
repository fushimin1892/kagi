library;

// メールアドレスなしで使うアカウントの ID（Session のように、個人情報を登録しない）。
// 端末で作る乱数で、k と 26 文字（base32・130 ビット）。サーバーには戻せない印だけが届く

import 'crypto.dart' as c;

const _alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
final _anonRe = RegExp(r'^k[a-z2-7]{26}$');

String generateAnonId() {
  final bytes = c.randomBytes(17);
  final out = StringBuffer('k');
  var buffer = 0;
  var bits = 0;
  for (final b in bytes) {
    buffer = (buffer << 8) | b;
    bits += 8;
    while (bits >= 5 && out.length < 27) {
      bits -= 5;
      out.write(_alphabet[(buffer >> bits) & 31]);
    }
    buffer &= (1 << bits) - 1;
  }
  return out.toString();
}

/// ログイン欄に入れた文字を整える。メールアドレスはそのまま、ID は区切りや大文字を取り除く
String normalizeAccountName(String input) {
  final t = input.trim();
  if (t.contains('@')) return t;
  final compact = t.toLowerCase().replaceAll(RegExp(r'[\s\-_]'), '');
  return _anonRe.hasMatch(compact) ? compact : t;
}

bool isAnonId(String s) => _anonRe.hasMatch(s);

/// 見やすく 9 文字ずつに区切る（例: kabcdefgh-ijklmnopq-rstuvwxyz）
String formatAnonId(String id) => isAnonId(id)
    ? '${id.substring(0, 9)}-${id.substring(9, 18)}-${id.substring(18)}'
    : id;

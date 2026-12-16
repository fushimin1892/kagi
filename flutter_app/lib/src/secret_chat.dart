library;

// 隠しページの「秘密のチャット」（Telegram のシークレットチャットに近いもの）。
// - 相手とは招待コードでつながる。お互いのメールアドレスやアカウントは見えない
// - 端末どうしで鍵を決め（X25519）、端末の中で暗号化してから送る。サーバーは中身も相手も知らない
// - 会話の記録はこの端末だけに、データの鍵（DEK）で暗号化して置く。サーバーからは受け取った時点で消える
// - 自動で消える時間（タイマー）を会話ごとに決められる

import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';

import 'api.dart';
import 'crypto.dart' as c;
import 'local_prefs.dart';
import 'secret_image_store.dart';

const _x25519 = DartX25519();

/// メッセージの鍵の順送り（前方秘匿性）。1 通ごとに鍵を作り、使った鍵とその元は捨てる。
/// 後から端末の鍵を盗まれても、それより前に中継を通った暗号文は開けない。
/// 届かなかった・順番が入れ替わった分のために、先の鍵をいくつか試し、飛ばした鍵だけ少し取っておく
const _ratchetWindow = 64;
const _maxSkipped = 100;

Future<Uint8List> _chainStart(String staticKey) => _hkdf(
  c.fromBase64(staticKey),
  utf8.encode('kagi-ratchet'),
  'kagi-secret|chain0',
);
Future<Uint8List> _chainNext(List<int> chain) =>
    _hkdf(chain, utf8.encode('kagi-ratchet'), 'kagi-secret|chain');

/// 鍵の交換のやり直し: 大もとの鍵と、新しく交換した鍵から、次の大もとの鍵と鍵の元を作る
Future<(Uint8List, Uint8List)> _rootStep(List<int> rk, List<int> dhOut) async =>
    (
      await _hkdf(dhOut, rk, 'kagi-dr|root'),
      await _hkdf(dhOut, rk, 'kagi-dr|chain'),
    );

/// 鍵の交換のやり直しで、何通先まで試すか・飛ばした鍵をいくつ取っておくか
const _drWindow = 64;
const _drMaxSkipped = 100;

Future<Uint8List> _messageKey(List<int> chain) =>
    _hkdf(chain, utf8.encode('kagi-ratchet'), 'kagi-secret|msg');
const _codePrefix = 'K1-';
const _maxMessages = 300;
const maxSecretText = 4000;

/// シークレットチャットを開かず、送りもしないまま、この時間がたったら、この端末の会話をすべて消す
/// （サーバーも、この時間＋1 時間だれも見ていない受け箱を消す。routes/relay.js）
const secretIdleLimit = Duration(hours: 10);

/// 画像は中継の 1 通の上限（暗号文 64KB）に収まるよう、30KB ずつに分けて送る。
/// 分けた 1 通はどれも同じ大きさにそろえる（中継から中身の大きさを見分けにくくする）
const _partBytes = 30 * 1024;
const _partPadded = 44 * 1024;
const _maxParts = 25;

/// 画像は大きさにかかわらず、いつもこの回数に分けて送る（足りない分は空の欠片）。
/// 1 回の大きさもそろえてあるので、中継からは、どの画像も同じ回数・同じ大きさに見える。
/// 送れる画像の上限（secret_image.dart の maxSecretImageBytes = 600KB）がちょうど収まる回数
const _imageParts = 20;

/// この端末に画像を取っておく数（古いものから消す）。画像は会話の記録とは別の場所に暗号化して置く
const _keepImages = kIsWeb ? 60 : 200;

/// 自動で消える時間の選択肢（秒。0 は消さない）
const secretTimers = <int, String>{
  0: 'オフ',
  30: '30 秒',
  300: '5 分',
  3600: '1 時間',
  86400: '1 日',
  604800: '1 週間',
};

String _id([int bytes = 16]) => c.toBase64Url(c.randomBytes(bytes));

Future<Uint8List> _hkdf(List<int> ikm, List<int> salt, String info) async {
  final key = await Hkdf(
    hmac: Hmac.sha256(),
    outputLength: 32,
  ).deriveKey(secretKey: SecretKey(ikm), nonce: salt, info: utf8.encode(info));
  return Uint8List.fromList(await key.extractBytes());
}

/// 二人とも同じになる確認用の絵文字（相手と見比べて、間に誰も入っていないことを確かめる）
const _emoji = [
  '🐶',
  '🐱',
  '🐭',
  '🐹',
  '🐰',
  '🦊',
  '🐻',
  '🐼',
  '🐨',
  '🐯',
  '🦁',
  '🐮',
  '🐷',
  '🐸',
  '🐵',
  '🐔',
  '🐧',
  '🐦',
  '🐤',
  '🦆',
  '🦉',
  '🐺',
  '🐴',
  '🦄',
  '🐝',
  '🐛',
  '🦋',
  '🐌',
  '🐞',
  '🐢',
  '🐍',
  '🐙',
  '🦀',
  '🐠',
  '🐬',
  '🐳',
  '🦒',
  '🐘',
  '🌵',
  '🌲',
  '🌻',
  '🌹',
  '🍄',
  '🌙',
  '⭐',
  '🔥',
  '🌈',
  '❄️',
  '🍎',
  '🍋',
  '🍉',
  '🍇',
  '🍓',
  '🍒',
  '🥝',
  '🍩',
  '🎈',
  '🎁',
  '🎵',
  '⚽',
  '🚀',
  '⛵',
  '🔑',
  '💎',
];

Future<String> _fingerprint(List<int> shared, String inviteId) async {
  final h = await _hkdf(shared, utf8.encode(inviteId), 'kagi-secret|check');
  return [for (var i = 0; i < 5; i++) _emoji[h[i] % _emoji.length]].join(' ');
}

class SecretMessage {
  SecretMessage({
    required this.id,
    required this.mine,
    required this.text,
    required this.at,
    this.expiresAt,
    this.ttl = 0,
    this.system = false,
    this.img,
    this.stored = false,
  });

  final String id;
  final bool mine;
  String text;
  final int at;

  /// 画像（以前の形: JPEG を base64 にしてメッセージの中に持っていたもの）。今は [stored] を使う
  String? img;

  /// 画像を、会話の記録とは別の置き場所（secret_image_store.dart）に暗号化して置いている
  bool stored;

  bool get hasImage => img != null || stored;

  /// 消えるまでの時刻。受け取ったものは、画面に出した（読んだ）ときから数える
  int? expiresAt;

  /// 自動で消える時間（秒）。読む前の受け取ったメッセージに付けておく
  final int ttl;
  final bool system;

  factory SecretMessage.fromJson(Map<String, dynamic> j) => SecretMessage(
    id: j['id'] as String,
    mine: j['m'] == true,
    text: j['t'] as String? ?? '',
    at: (j['at'] as num).toInt(),
    expiresAt: (j['x'] as num?)?.toInt(),
    ttl: (j['tl'] as num?)?.toInt() ?? 0,
    system: j['s'] == true,
    img: j['im'] as String?,
    stored: j['is'] == true,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'm': mine,
    't': text,
    'at': at,
    if (expiresAt != null) 'x': expiresAt,
    if (ttl > 0) 'tl': ttl,
    if (system) 's': true,
    if (img != null) 'im': img,
    if (stored) 'is': true,
  };
}

class SecretChat {
  SecretChat({
    required this.id,
    required this.peerName,
    required this.myName,
    required this.myBox,
    required this.myBoxKey,
    required this.peerBox,
    this.sendKey,
    this.recvKey,
    required this.check,
    required this.createdAt,
    this.sendChain,
    this.sendN = 0,
    this.recvChain,
    this.recvN = 0,
    this.peerV2 = false,
    Map<String, String>? skipped,
    this.dr,
    this.timer = 0,
    this.closed = false,
    this.unread = 0,
    List<SecretMessage>? messages,
    List<String>? seen,
    Map<String, Map<String, dynamic>>? parts,
  }) : messages = messages ?? [],
       seen = seen ?? [],
       parts = parts ?? {},
       skipped = skipped ?? {};

  final String id;
  String peerName;
  final String myName;
  final String myBox;
  final String myBoxKey;

  /// 相手の受け箱。ID で始めた会話は、相手が承認するまで空（送れない）
  String peerBox;

  /// ID で会話を申し込んで相手の承認を待っている、または鍵の交換のやり直しで、相手の最初の 1 通を待っている
  bool get waiting => peerBox.isEmpty || (dr != null && dr!['cks'] == null);

  /// 最初に決めた鍵（以前の形）。鍵の順送りに切り替えたら捨てる（null）
  String? sendKey;
  String? recvKey;

  /// 鍵の順送りの、いまの元（送る側・受け取る側）と、何通目か
  String? sendChain;
  int sendN;
  String? recvChain;
  int recvN;

  /// 相手のアプリも鍵の順送りに対応している（相手から知らせが届いた）
  bool peerV2;

  /// 飛ばした（まだ届いていない）メッセージの鍵（何通目 → 鍵）
  final Map<String, String> skipped;

  /// 鍵の交換のやり直し（ダブルラチェット）の状態。相手も対応している会話だけ（null なら使わない）。
  /// rk: 大もとの鍵 / dhs: 自分のいまの鍵の種 / dhsPub / dhr: 相手のいまの公開鍵 /
  /// cks・ckr: 送る・受け取る鍵の元 / ns・nr: 何通目 / sk: 飛ばした鍵（"公開鍵|何通目" → 鍵）
  Map<String, dynamic>? dr;
  final String check;
  final int createdAt;
  int timer;
  bool closed;
  int unread;
  final List<SecretMessage> messages;

  /// 受け取り済みの ID（同じものを二度出さない）
  final List<String> seen;

  /// 分けて届く画像の、受け取り途中のもの（ID → {of, at, tm, d: [base64 の欠片]}）
  final Map<String, Map<String, dynamic>> parts;

  factory SecretChat.fromJson(Map<String, dynamic> j) => SecretChat(
    id: j['id'] as String,
    peerName: j['pn'] as String,
    myName: j['mn'] as String,
    myBox: j['mb'] as String,
    myBoxKey: j['mk'] as String,
    peerBox: j['pb'] as String,
    sendKey: j['sk'] as String?,
    recvKey: j['rk'] as String?,
    sendChain: j['xs'] as String?,
    sendN: (j['xn'] as num?)?.toInt() ?? 0,
    recvChain: j['xr'] as String?,
    recvN: (j['xm'] as num?)?.toInt() ?? 0,
    peerV2: j['p2'] == true,
    skipped: ((j['xk'] as Map?) ?? const {}).map(
      (k, v) => MapEntry(k as String, v as String),
    ),
    dr: (j['dr'] as Map?)?.cast<String, dynamic>(),
    check: j['ck'] as String,
    createdAt: (j['at'] as num).toInt(),
    timer: (j['tm'] as num?)?.toInt() ?? 0,
    closed: j['cl'] == true,
    unread: (j['un'] as num?)?.toInt() ?? 0,
    messages: [
      for (final m in (j['ms'] as List? ?? const []))
        SecretMessage.fromJson((m as Map).cast<String, dynamic>()),
    ],
    seen: [for (final s in (j['sn'] as List? ?? const [])) s as String],
    parts: {
      for (final e in ((j['pt'] as Map?) ?? const {}).entries)
        e.key as String: (e.value as Map).cast<String, dynamic>(),
    },
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'pn': peerName,
    'mn': myName,
    'mb': myBox,
    'mk': myBoxKey,
    'pb': peerBox,
    if (sendKey != null) 'sk': sendKey,
    if (recvKey != null) 'rk': recvKey,
    if (sendChain != null) 'xs': sendChain,
    'xn': sendN,
    if (recvChain != null) 'xr': recvChain,
    'xm': recvN,
    if (peerV2) 'p2': true,
    if (skipped.isNotEmpty) 'xk': skipped,
    if (dr != null) 'dr': dr,
    'ck': check,
    'at': createdAt,
    'tm': timer,
    'cl': closed,
    'un': unread,
    'ms': [for (final m in messages) m.toJson()],
    'sn': seen,
    if (parts.isNotEmpty) 'pt': parts,
  };

  int get lastAt => messages.isEmpty ? createdAt : messages.last.at;
}

/// ID 宛に届いた、会話の申し込み（承認するまで会話は始まらない）
class SecretRequest {
  SecretRequest({
    required this.id,
    required this.peerName,
    required this.peerBox,
    required this.sendKey,
    required this.recvKey,
    required this.check,
    required this.at,
    this.drKey,
  });

  final String id;
  final String peerName;
  final String peerBox;
  final String sendKey;
  final String recvKey;
  final String check;
  final int at;

  /// 相手が鍵の交換のやり直しに対応していれば、その最初の鍵（相手の使い捨て公開鍵は [id]）
  final String? drKey;

  factory SecretRequest.fromJson(Map<String, dynamic> j) => SecretRequest(
    id: j['id'] as String,
    peerName: j['pn'] as String,
    peerBox: j['pb'] as String,
    sendKey: j['sk'] as String,
    recvKey: j['rk'] as String,
    check: j['ck'] as String,
    at: (j['at'] as num).toInt(),
    drKey: j['dk'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'pn': peerName,
    'pb': peerBox,
    'sk': sendKey,
    'rk': recvKey,
    'ck': check,
    'at': at,
    if (drKey != null) 'dk': drKey,
  };
}

// ---- チャット ID（Session のように、ID を教え合うだけで会話を始められる） ----
// ID は X25519 の公開鍵（と打ち間違いを見つける 2 文字）。秘密鍵は、アカウントのデータの鍵から作るので、
// この端末に別に保存しない（同じアカウントなら、どの端末でも同じ ID）。
// ID 宛の受け箱（中継）の場所と鍵も、ID と秘密鍵から決まる。中継は、誰の受け箱かを知らない

const _b32 = 'abcdefghijklmnopqrstuvwxyz234567';

String _base32(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final b in bytes) {
    buffer = (buffer << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(_b32[(buffer >> bits) & 31]);
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) out.write(_b32[(buffer << (5 - bits)) & 31]);
  return out.toString();
}

Uint8List? _unbase32(String text) {
  final out = <int>[];
  var buffer = 0;
  var bits = 0;
  for (final ch in text.split('')) {
    final v = _b32.indexOf(ch);
    if (v < 0) return null;
    buffer = (buffer << 5) | v;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.add((buffer >> bits) & 255);
    }
    buffer &= (1 << bits) - 1;
  }
  return Uint8List.fromList(out);
}

Future<String> _chatIdOf(List<int> pub) async {
  final sum = (await Sha256().hash([...utf8.encode('kagi-chat-id|'), ...pub]))
      .bytes;
  return 's${_base32(pub)}${_base32(sum.sublist(0, 2)).substring(0, 2)}';
}

/// 見やすく 5 文字ずつに区切る
String formatChatId(String id) {
  final parts = <String>[];
  for (var i = 0; i < id.length; i += 5) {
    parts.add(id.substring(i, i + 5 > id.length ? id.length : i + 5));
  }
  return parts.join(' ');
}

/// 入れられた ID から公開鍵を取り出す（形が違う・打ち間違いなら null）
Future<Uint8List?> _parseChatId(String input) async {
  final t = input.toLowerCase().replaceAll(RegExp(r'[\s\-]'), '');
  if (t.length != 55 || !t.startsWith('s')) return null;
  final pub = _unbase32(t.substring(1, 53));
  if (pub == null || pub.length != 32) return null;
  return await _chatIdOf(pub) == t ? pub : null;
}

String _inboxOf(List<int> pub) =>
    c.toBase64Url(Uint8List.fromList(pub)).substring(0, 32);

/// 自分が作って、相手の参加を待っている招待
class SecretInvite {
  SecretInvite({
    required this.id,
    required this.code,
    required this.takeKey,
    required this.inviteKey,
    required this.seed,
    required this.myName,
    required this.myBox,
    required this.myBoxKey,
    required this.createdAt,
  });

  final String id;
  final String code;
  final String takeKey;
  final String inviteKey;
  final String seed;
  final String myName;
  final String myBox;
  final String myBoxKey;
  final int createdAt;

  factory SecretInvite.fromJson(Map<String, dynamic> j) => SecretInvite(
    id: j['id'] as String,
    code: j['code'] as String,
    takeKey: j['tk'] as String,
    inviteKey: j['ik'] as String,
    seed: j['sd'] as String,
    myName: j['mn'] as String,
    myBox: j['mb'] as String,
    myBoxKey: j['mk'] as String,
    createdAt: (j['at'] as num).toInt(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'code': code,
    'tk': takeKey,
    'ik': inviteKey,
    'sd': seed,
    'mn': myName,
    'mb': myBox,
    'mk': myBoxKey,
    'at': createdAt,
  };

  bool get expired =>
      DateTime.now().millisecondsSinceEpoch - createdAt >
      const Duration(hours: 24).inMilliseconds;
}

/// メモの合言葉（新しいメモの本文と色の組み合わせ）。管理者が決め、サーバーには照合用の印
/// （PBKDF2）だけがある。アプリは同じ計算をして見比べる。印はふだんの /api/auth/me に入っているので、
/// 照合しても特別な通信は起きない
class SecretPhrase {
  static Map<String, dynamic>? _tag;
  static DateTime? _fetchedAt;

  static Future<Map<String, dynamic>?> _current() async {
    final at = _fetchedAt;
    if (at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 1)) {
      return _tag;
    }
    final me = await api.get(
      '/api/auth/me',
      timeout: const Duration(seconds: 15),
    );
    final tag = me['memoTag'];
    _tag = tag is Map ? tag.cast<String, dynamic>() : null;
    _fetchedAt = DateTime.now();
    return _tag;
  }

  static Future<bool> matches(String text, int color) async {
    final t = text.trim();
    if (t.runes.length < 12 || t.runes.length > 100) return false;
    Map<String, dynamic>? tag;
    try {
      tag = await _current();
    } catch (_) {
      return false; // つながらないときは、ふつうのメモとして扱う
    }
    if (tag == null) return false;
    final mark = await c.memoTagMark(
      t,
      color,
      c.fromBase64(tag['salt'] as String),
      (tag['iterations'] as num).toInt(),
    );
    return c.bytesEqual(mark, c.fromBase64(tag['mark'] as String));
  }

  static void forget() {
    _tag = null;
    _fetchedAt = null;
  }
}

class SecretVault extends ChangeNotifier {
  SecretVault._();
  static final instance = SecretVault._();

  /// テストで二人分の端末を作るため
  @visibleForTesting
  factory SecretVault.forTest() => SecretVault._();

  String? _userId;
  Uint8List? _dek;
  final List<SecretChat> chats = [];
  final List<SecretInvite> invites = [];
  final List<SecretRequest> requests = [];

  /// 自分のチャット ID（開いている間だけ分かる）
  String? chatId;
  SimpleKeyPair? _identity;
  Uint8List? _identityPub;
  String? _inboxKey;
  Timer? _poll;
  bool _syncing = false;
  int _watchers = 0;

  static String _key(String userId) => 'kagi.memo.cache.$userId';

  bool get ready => _dek != null;

  /// 最後にシークレットチャットを開いた・送った時刻（ミリ秒）
  int _lastActive = 0;

  /// ログアウト・端末の鍵の消去で、この端末の秘密のチャットと合言葉をすべて消す
  static Future<void> wipe(String userId) async {
    instance.close();
    await writeLocalPref(_key(userId), null);
    await clearSecretImages(userId);
    SecretPhrase.forget();
  }

  // ---- 画像の置き場所 ----

  final Map<String, Uint8List> _imgCache = {};

  Future<void> _storeImage(String id, Uint8List bytes) async {
    final dek = _dek;
    final userId = _userId;
    if (dek == null || userId == null) throw StateError('ロック中です');
    final sealed = await c.seal(dek, bytes);
    await putSecretImage(userId, id, jsonEncode(sealed.toJson()));
    _remember(id, bytes);
  }

  void _remember(String id, Uint8List bytes) {
    _imgCache.remove(id);
    _imgCache[id] = bytes;
    while (_imgCache.length > 24) {
      _imgCache.remove(_imgCache.keys.first);
    }
  }

  /// 読み出し済みなら、その画像（待たずに出せる）
  Uint8List? cachedImage(SecretMessage m) => _imgCache[m.id];

  /// メッセージの画像を読み出す（端末の中で復号する）。消えていれば null
  Future<Uint8List?> imageOf(SecretMessage m) async {
    final hit = _imgCache[m.id];
    if (hit != null) return hit;
    final inline = m.img;
    if (inline != null) return c.fromBase64(inline);
    final dek = _dek;
    final userId = _userId;
    if (!m.stored || dek == null || userId == null) return null;
    try {
      final raw = await getSecretImage(userId, m.id);
      if (raw == null) return null;
      final bytes = await c.open(
        dek,
        c.Sealed.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>()),
      );
      _remember(m.id, bytes);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  void _forgetImage(SecretMessage m) {
    _imgCache.remove(m.id);
    final userId = _userId;
    if (m.stored && userId != null) {
      unawaited(deleteSecretImage(userId, m.id));
    }
    m.img = null;
    m.stored = false;
  }

  /// 以前の形（メッセージの中の画像）を、別の置き場所へ移す
  Future<bool> _moveInlineImages() async {
    var moved = false;
    for (final chat in chats) {
      for (final m in chat.messages) {
        final inline = m.img;
        if (inline == null) continue;
        try {
          await _storeImage(m.id, c.fromBase64(inline));
          m.img = null;
          m.stored = true;
          moved = true;
        } catch (_) {
          return moved;
        }
      }
    }
    return moved;
  }

  Future<void> open(String userId, Uint8List dek) async {
    if (_userId == userId && _dek != null && c.bytesEqual(_dek!, dek)) return;
    _userId = userId;
    _dek = dek;
    chats.clear();
    invites.clear();
    final raw = await readLocalPref(_key(userId));
    if (raw != null && raw.isNotEmpty) {
      final j = await c.openJson(
        dek,
        c.Sealed.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>()),
      );
      for (final x in (j['chats'] as List? ?? const [])) {
        chats.add(SecretChat.fromJson((x as Map).cast<String, dynamic>()));
      }
      for (final x in (j['invites'] as List? ?? const [])) {
        invites.add(SecretInvite.fromJson((x as Map).cast<String, dynamic>()));
      }
      for (final x in (j['requests'] as List? ?? const [])) {
        requests.add(
          SecretRequest.fromJson((x as Map).cast<String, dynamic>()),
        );
      }
      _lastActive = (j['la'] as num?)?.toInt() ?? 0;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lastActive == 0) _lastActive = now;
    if ((chats.isNotEmpty || invites.isNotEmpty || requests.isNotEmpty) &&
        now - _lastActive > secretIdleLimit.inMilliseconds) {
      await _expireAll();
      notifyListeners();
      return;
    }
    _dropExpired();
    if (await _moveInlineImages()) await _save();
    notifyListeners();
  }

  /// ロックしたら鍵と中身をメモリから捨てる
  void close() {
    _poll?.cancel();
    _poll = null;
    _watchers = 0;
    _dek = null;
    _userId = null;
    chats.clear();
    invites.clear();
    _imgCache.clear();
    requests.clear();
    chatId = null;
    _identity = null;
    _identityPub = null;
    _inboxKey = null;
    notifyListeners();
  }

  /// アカウントのデータの鍵から、チャット ID の鍵を作る（保存しない・どの端末でも同じ）
  Future<void> _ensureIdentity() async {
    final dek = _dek;
    if (dek == null || _identity != null) return;
    final seed = await _hkdf(
      dek,
      utf8.encode('kagi-chat-id'),
      'kagi-secret|identity',
    );
    final kp = await _x25519.newKeyPairFromSeed(seed);
    final pub = Uint8List.fromList((await kp.extractPublicKey()).bytes);
    _identity = kp;
    _identityPub = pub;
    _inboxKey = c.toBase64Url(
      await _hkdf(seed, utf8.encode('kagi-chat-id'), 'kagi-secret|inbox-key'),
    );
    chatId = await _chatIdOf(pub);
    notifyListeners();
  }

  /// 自分の ID 宛の受け箱を、中継に用意する（だれも見なければ中継が消すので、開くたびに作り直す）
  Future<void> _ensureInbox() async {
    await _ensureIdentity();
    final pub = _identityPub;
    final key = _inboxKey;
    if (pub == null || key == null) return;
    try {
      await api.post('/api/relay/boxes', {
        'id': _inboxOf(pub),
        'key': key,
      }, auth: false);
    } on ApiException catch (err) {
      if (err.status != 409) rethrow; // もうある
    }
  }

  /// 自分のチャット ID（ID 宛の受け箱も用意してから返す）
  Future<String> myChatId() async {
    await _ensureInbox();
    return chatId!;
  }

  /// 相手のチャット ID で会話を申し込む。相手が承認すると話せるようになる
  Future<SecretChat> startById(String peerId, String myName) async {
    await _ensureIdentity();
    final peerPub = await _parseChatId(peerId);
    if (peerPub == null) {
      throw ApiException(0, 'bad_id', 'チャット ID の形が違います（打ち間違いがないか確かめてください）');
    }
    if (c.bytesEqual(peerPub, _identityPub!)) {
      throw ApiException(0, 'self', '自分の ID です');
    }
    final ephSeed = c.randomBytes(32);
    final eph = await _x25519.newKeyPairFromSeed(ephSeed);
    final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
    final shared = await (await _x25519.sharedSecretKey(
      keyPair: eph,
      remotePublicKey: SimplePublicKey(peerPub, type: KeyPairType.x25519),
    )).extractBytes();
    final myBox = _id();
    final myBoxKey = _id(24);
    await api.post('/api/relay/boxes', {
      'id': myBox,
      'key': myBoxKey,
    }, auth: false);
    final reqKey = await _hkdf(shared, ephPub, 'kagi-secret|id|request');
    // 申し込みも、名前の長さで見分けられないよう同じ大きさにそろえる
    final sealed = await c.sealJson(
      reqKey,
      {'box': myBox, 'name': myName, 'v': 2, 'dr': true},
      limit: 5000,
      minimum: 2048,
    );
    // 使い捨ての公開鍵は、暗号文の「iv」の後ろに付けて送る（相手はこれで同じ鍵を作る）
    await api.post('/api/relay/boxes/${_inboxOf(peerPub)}/send', {
      'iv': '${sealed.iv}.${c.toBase64Url(ephPub)}',
      'ct': sealed.ct,
    }, auth: false);
    final chat = SecretChat(
      id: _id(),
      peerName:
          'ID ${formatChatId(await _chatIdOf(peerPub)).substring(0, 11)}…',
      myName: myName,
      myBox: myBox,
      myBoxKey: myBoxKey,
      peerBox: '',
      sendKey: c.toBase64(await _hkdf(shared, ephPub, 'kagi-secret|id|a2b')),
      recvKey: c.toBase64(await _hkdf(shared, ephPub, 'kagi-secret|id|b2a')),
      check: await _fingerprint(shared, c.toBase64Url(ephPub)),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      peerV2: true,
      messages: [_system('会話を申し込みました。相手が承認すると話せます')],
      // 相手が対応していれば、相手の最初の 1 通（承認の知らせ）で鍵の交換が始まる。
      // 対応していなければ、その 1 通が今までの方式で届くので、そこで使うのをやめる
      dr: await _drStartReceiver(
        await _hkdf(shared, ephPub, 'kagi-dr|sk'),
        ephSeed,
      ),
    );
    await _startRatchet(chat);
    chats.add(chat);
    _active();
    await _save();
    notifyListeners();
    return chat;
  }

  /// 自分の ID 宛の受け箱から、申し込みを受け取る
  Future<bool> _fetchInbox() async {
    await _ensureIdentity();
    final pub = _identityPub;
    final key = _inboxKey;
    final me = _identity;
    if (pub == null || key == null || me == null) return false;
    Map<String, dynamic> res;
    try {
      res = await api.post('/api/relay/boxes/${_inboxOf(pub)}/fetch', {
        'key': key,
      }, auth: false);
    } on ApiException catch (err) {
      if (err.status == 404) {
        await _ensureInbox();
        return false;
      }
      rethrow;
    }
    final items = (res['items'] as List?) ?? const [];
    if (items.isEmpty) return false;
    final ack = <String>[];
    for (final raw in items) {
      final item = (raw as Map).cast<String, dynamic>();
      ack.add(item['id'] as String);
      if (requests.length >= 50) continue; // 申し込みは 50 件まで（荒らし対策）
      try {
        final ivParts = (item['iv'] as String).split('.');
        if (ivParts.length != 2) continue;
        final ephPub = c.fromBase64(ivParts[1]);
        if (ephPub.length != 32) continue;
        final shared = await (await _x25519.sharedSecretKey(
          keyPair: me,
          remotePublicKey: SimplePublicKey(ephPub, type: KeyPairType.x25519),
        )).extractBytes();
        final body = await c.openJson(
          await _hkdf(shared, ephPub, 'kagi-secret|id|request'),
          c.Sealed(ivParts[0], item['ct'] as String),
        );
        final box = body['box'];
        if (box is! String || box.isEmpty) continue;
        final rid = c.toBase64Url(ephPub);
        if (requests.any((r) => r.id == rid)) continue;
        requests.add(
          SecretRequest(
            id: rid,
            drKey: body['dr'] == true
                ? c.toBase64(await _hkdf(shared, ephPub, 'kagi-dr|sk'))
                : null,
            peerName: _cleanName(body['name']),
            peerBox: box,
            sendKey: c.toBase64(
              await _hkdf(shared, ephPub, 'kagi-secret|id|b2a'),
            ),
            recvKey: c.toBase64(
              await _hkdf(shared, ephPub, 'kagi-secret|id|a2b'),
            ),
            check: await _fingerprint(shared, rid),
            at: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      } catch (_) {
        // 開けないもの（形が違う・別の鍵）は捨てる
      }
    }
    await _save();
    await api.post('/api/relay/boxes/${_inboxOf(pub)}/fetch', {
      'key': key,
      'ack': ack,
    }, auth: false);
    return true;
  }

  /// 申し込みを承認して、会話を始める（相手に自分の受け箱を知らせる）
  Future<SecretChat> acceptRequest(SecretRequest request, String myName) async {
    final myBox = _id();
    final myBoxKey = _id(24);
    await api.post('/api/relay/boxes', {
      'id': myBox,
      'key': myBoxKey,
    }, auth: false);
    final chat = SecretChat(
      id: _id(),
      peerName: request.peerName,
      myName: myName,
      myBox: myBox,
      myBoxKey: myBoxKey,
      peerBox: request.peerBox,
      sendKey: request.sendKey,
      recvKey: request.recvKey,
      check: request.check,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      peerV2: true,
      dr: request.drKey == null
          ? null
          : await _drStartSender(
              c.fromBase64(request.drKey!),
              c.fromBase64(request.id),
            ),
    );
    await _startRatchet(chat);
    await _post(chat, {
      'k': 'hello',
      'box': myBox,
      'name': myName,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    requests.remove(request);
    chats.add(chat);
    _active();
    await _save();
    notifyListeners();
    return chat;
  }

  Future<void> declineRequest(SecretRequest request) async {
    requests.remove(request);
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    final dek = _dek;
    final userId = _userId;
    if (dek == null || userId == null) return;
    _trimImages(_keepImages);
    for (var keep = _keepImages; ; keep ~/= 2) {
      final sealed = await c.sealJson(dek, {
        'chats': [for (final x in chats) x.toJson()],
        'invites': [for (final x in invites) x.toJson()],
        'requests': [for (final x in requests) x.toJson()],
        'la': _lastActive,
      });
      try {
        await writeLocalPref(_key(userId), jsonEncode(sealed.toJson()));
        return;
      } catch (_) {
        // 端末に入りきらないときは、古い画像から消してやり直す
        if (keep == 0 || !_trimImages(keep ~/ 2)) rethrow;
      }
    }
  }

  /// 画像を新しいものから [keep] 枚だけ残し、それより古いものは中身を消す。消したら true
  bool _trimImages(int keep) {
    final withImg = [
      for (final chat in chats)
        for (final m in chat.messages)
          if (m.hasImage) m,
    ]..sort((a, b) => b.at.compareTo(a.at));
    if (withImg.length <= keep) return false;
    for (final m in withImg.skip(keep)) {
      _forgetImage(m);
      m.text = '（古い画像は、この端末から消えました）';
    }
    return true;
  }

  bool _dropExpired() {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final chat in chats) {
      final gone = [
        for (final m in chat.messages)
          if (m.expiresAt != null && m.expiresAt! <= now) m,
      ];
      for (final m in gone) {
        _forgetImage(m);
        chat.messages.remove(m);
        changed = true;
      }
      final stale = [
        for (final e in chat.parts.entries)
          if (now - ((e.value['at'] as num?)?.toInt() ?? 0) >
              const Duration(days: 7).inMilliseconds)
            e.key,
      ];
      for (final k in stale) {
        chat.parts.remove(k);
        changed = true;
      }
    }
    final before = invites.length;
    invites.removeWhere((i) => i.expired);
    return changed || invites.length != before;
  }

  /// 画面が開いている間だけ、2〜4 秒のばらばらな間隔で受け取りに行く
  /// （決まった間隔だと、中継から見て同じ人の問い合わせだと見分けやすい）
  void watch() {
    _watchers++;
    _active();
    unawaited(_ensureInbox().catchError((_) {}));
    if (_poll == null) _schedule();
    unawaited(sync());
  }

  void _schedule() {
    final wait =
        2000 + c.randomBytes(2).buffer.asByteData().getUint16(0) % 2001;
    late final Timer timer;
    timer = Timer(Duration(milliseconds: wait), () async {
      if (_watchers == 0) return;
      await sync();
      // 待っている間に閉じて開き直されたら、新しい方に任せる（二重に回さない）
      if (_watchers > 0 && identical(_poll, timer)) _schedule();
    });
    _poll = timer;
  }

  void unwatch() {
    _watchers = (_watchers - 1).clamp(0, 1 << 20);
    if (_watchers == 0) {
      _poll?.cancel();
      _poll = null;
    }
  }

  /// シークレットチャットを使った（開いた・送った）。10 時間の数え直し
  void _active() {
    _lastActive = DateTime.now().millisecondsSinceEpoch;
    unawaited(_save());
  }

  /// 10 時間使わなかったときに、すべて消す。相手には会話を終えたことを知らせ、受け箱と招待も消す
  /// （つながらなくても、この端末の分は必ず消す。サーバーの受け箱は、だれも見なければ自動で消える）
  Future<void> _expireAll() async {
    final userId = _userId;
    for (final chat in [...chats]) {
      if (!chat.closed) {
        try {
          await _post(chat, {
            'k': 'bye',
            'at': DateTime.now().millisecondsSinceEpoch,
          });
        } catch (_) {}
      }
      try {
        await api.post('/api/relay/boxes/${chat.myBox}/close', {
          'key': chat.myBoxKey,
        }, auth: false);
      } catch (_) {}
    }
    for (final invite in [...invites]) {
      try {
        await api.post('/api/relay/invites/${invite.id}/cancel', {
          'key': invite.takeKey,
        }, auth: false);
        await api.post('/api/relay/boxes/${invite.myBox}/close', {
          'key': invite.myBoxKey,
        }, auth: false);
      } catch (_) {}
    }
    chats.clear();
    invites.clear();
    requests.clear();
    _imgCache.clear();
    _lastActive = DateTime.now().millisecondsSinceEpoch;
    if (userId != null) {
      await writeLocalPref(_key(userId), null);
      await clearSecretImages(userId);
    }
  }

  /// ロックを解いたときに呼ぶ。10 時間シークレットチャットを使っていなければ、開かなくても消す
  static Future<void> expireIfIdle(String userId, Uint8List dek) async {
    final v = instance;
    if (v._userId == userId && v._dek != null) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if ((v.chats.isNotEmpty ||
              v.invites.isNotEmpty ||
              v.requests.isNotEmpty) &&
          now - v._lastActive > secretIdleLimit.inMilliseconds) {
        await v._expireAll();
        v.notifyListeners();
      }
      return;
    }
    final raw = await readLocalPref(_key(userId));
    if (raw == null || raw.isEmpty) return;
    try {
      await v.open(userId, dek);
    } finally {
      // 開いたのは確かめるためだけ。画面で使っていなければ、鍵と中身をメモリから捨てる
      if (v._watchers == 0) v.close();
    }
  }

  // ---- 招待 ----

  Future<SecretInvite> createInvite(String myName) async {
    final seed = c.randomBytes(32);
    final kp = await _x25519.newKeyPairFromSeed(seed);
    final pub = (await kp.extractPublicKey()).bytes;
    final idBytes = c.randomBytes(16);
    final inviteKey = c.randomBytes(32);
    final takeKey = _id(24);
    final myBox = _id();
    final myBoxKey = _id(24);
    final id = c.toBase64Url(idBytes);
    await api.post('/api/relay/boxes', {
      'id': myBox,
      'key': myBoxKey,
    }, auth: false);
    // 招待も名前の長さで見分けられないよう、同じ大きさにそろえる（中継の上限は暗号文 8KB）
    final offer = await c.sealJson(
      inviteKey,
      {'box': myBox, 'name': myName, 'v': 2, 'dr': true},
      limit: 5000,
      minimum: 2048,
    );
    await api.post('/api/relay/invites', {
      'id': id,
      'key': takeKey,
      'pub': c.toBase64(pub),
      'offer': offer.toJson(),
    }, auth: false);
    final fp = (await Sha256().hash(pub)).bytes.sublist(0, 8);
    final code =
        _codePrefix + c.toBase64Url(c.concatBytes([idBytes, inviteKey, fp]));
    final invite = SecretInvite(
      id: id,
      code: code,
      takeKey: takeKey,
      inviteKey: c.toBase64(inviteKey),
      seed: c.toBase64(seed),
      myName: myName,
      myBox: myBox,
      myBoxKey: myBoxKey,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    invites.add(invite);
    await _save();
    notifyListeners();
    return invite;
  }

  Future<void> cancelInvite(SecretInvite invite) async {
    invites.remove(invite);
    await _save();
    notifyListeners();
    try {
      await api.post('/api/relay/invites/${invite.id}/cancel', {
        'key': invite.takeKey,
      }, auth: false);
      await api.post('/api/relay/boxes/${invite.myBox}/close', {
        'key': invite.myBoxKey,
      }, auth: false);
    } catch (_) {}
  }

  /// 相手の招待コードで参加する
  Future<SecretChat> join(String code, String myName) async {
    final raw = code.trim().replaceAll(RegExp(r'\s'), '');
    if (!raw.startsWith(_codePrefix)) {
      throw ApiException(0, 'bad_code', '招待コードの形が違います');
    }
    Uint8List bytes;
    try {
      bytes = c.fromBase64(raw.substring(_codePrefix.length));
    } catch (_) {
      throw ApiException(0, 'bad_code', '招待コードの形が違います');
    }
    if (bytes.length != 56) {
      throw ApiException(0, 'bad_code', '招待コードが途中で切れています');
    }
    final idBytes = bytes.sublist(0, 16);
    final inviteKey = bytes.sublist(16, 48);
    final fp = bytes.sublist(48, 56);
    final id = c.toBase64Url(idBytes);
    final opened = await api.post(
      '/api/relay/invites/$id/open',
      {},
      auth: false,
    );
    final peerPub = c.fromBase64(opened['pub'] as String);
    final realFp = (await Sha256().hash(peerPub)).bytes.sublist(0, 8);
    if (!c.bytesEqual(realFp, fp)) {
      throw ApiException(
        0,
        'bad_invite',
        '招待の中身が書き換えられています。新しい招待コードをもらってください。',
      );
    }
    final offer = await c.openJson(
      inviteKey,
      c.Sealed.fromJson((opened['offer'] as Map).cast<String, dynamic>()),
    );
    final kp = await _x25519.newKeyPairFromSeed(c.randomBytes(32));
    final myPub = (await kp.extractPublicKey()).bytes;
    final shared = await (await _x25519.sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(peerPub, type: KeyPairType.x25519),
    )).extractBytes();
    final myBox = _id();
    final myBoxKey = _id(24);
    await api.post('/api/relay/boxes', {
      'id': myBox,
      'key': myBoxKey,
    }, auth: false);
    final reply = await c.sealJson(
      inviteKey,
      {
        'pub': c.toBase64(myPub),
        'box': myBox,
        'name': myName,
        'v': 2,
        if (offer['dr'] == true) 'dr': true,
      },
      limit: 5000,
      minimum: 2048,
    );
    await api.post('/api/relay/invites/$id/reply', {
      'reply': reply.toJson(),
    }, auth: false);
    final chat = SecretChat(
      id: _id(),
      peerName: _cleanName(offer['name']),
      myName: myName,
      myBox: myBox,
      myBoxKey: myBoxKey,
      peerBox: offer['box'] as String,
      sendKey: c.toBase64(await _hkdf(shared, idBytes, 'kagi-secret|b2a')),
      recvKey: c.toBase64(await _hkdf(shared, idBytes, 'kagi-secret|a2b')),
      check: await _fingerprint(shared, id),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      peerV2: offer['v'] == 2,
    );
    await _startRatchet(chat);
    if (offer['dr'] == true) {
      // 参加した側は、招待した人の公開鍵を知っているので、すぐ最初の交換ができる（送る側から始める）
      chat.dr = await _drStartSender(
        await _hkdf(shared, idBytes, 'kagi-dr|sk'),
        peerPub,
      );
    }
    chats.add(chat);
    await _save();
    if (chat.dr != null) {
      // 招待した人が送れるように、最初の 1 通（中身なし）を送っておく
      try {
        await _post(chat, {
          'k': 'init',
          'at': DateTime.now().millisecondsSinceEpoch,
        });
      } catch (_) {}
    }
    notifyListeners();
    return chat;
  }

  String _cleanName(Object? name) {
    final s = (name is String ? name : '').trim();
    if (s.isEmpty) return '名無し';
    return s.length > 30 ? s.substring(0, 30) : s;
  }

  Future<bool> _takeInvite(SecretInvite invite) async {
    final res = await api.post('/api/relay/invites/${invite.id}/take', {
      'key': invite.takeKey,
    }, auth: false);
    final sealed = res['reply'];
    if (sealed == null) return false;
    final inviteKey = c.fromBase64(invite.inviteKey);
    final reply = await c.openJson(
      inviteKey,
      c.Sealed.fromJson((sealed as Map).cast<String, dynamic>()),
    );
    final kp = await _x25519.newKeyPairFromSeed(c.fromBase64(invite.seed));
    final shared = await (await _x25519.sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(
        c.fromBase64(reply['pub'] as String),
        type: KeyPairType.x25519,
      ),
    )).extractBytes();
    final idBytes = c.fromBase64(invite.id);
    final chat = SecretChat(
      id: _id(),
      peerName: _cleanName(reply['name']),
      myName: invite.myName,
      myBox: invite.myBox,
      myBoxKey: invite.myBoxKey,
      peerBox: reply['box'] as String,
      sendKey: c.toBase64(await _hkdf(shared, idBytes, 'kagi-secret|a2b')),
      recvKey: c.toBase64(await _hkdf(shared, idBytes, 'kagi-secret|b2a')),
      check: await _fingerprint(shared, invite.id),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      peerV2: reply['v'] == 2,
      dr: reply['dr'] == true
          ? await _drStartReceiver(
              await _hkdf(shared, idBytes, 'kagi-dr|sk'),
              c.fromBase64(invite.seed),
            )
          : null,
      unread: 1,
      messages: [
        SecretMessage(
          id: _id(8),
          mine: false,
          system: true,
          text: '相手が参加しました',
          at: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
    );
    await _startRatchet(chat);
    chats.add(chat);
    invites.remove(invite);
    return true;
  }

  // ---- 鍵の交換のやり直し（ダブルラチェット） ----
  // 話す向きが変わるたびに、新しい使い捨ての鍵で交換し直す。
  // 端末の鍵がいったん盗まれても、次の交換からは、盗んだ人に読めなくなる（乗っ取りからの回復）

  /// 相手の公開鍵を知っている側（先に送る側）の最初の状態
  Future<Map<String, dynamic>> _drStartSender(
    List<int> sk,
    List<int> peerPub,
  ) async {
    final seed = c.randomBytes(32);
    final kp = await _x25519.newKeyPairFromSeed(seed);
    final pub = (await kp.extractPublicKey()).bytes;
    final out = await _dh(kp, peerPub);
    final (rk, cks) = await _rootStep(sk, out);
    return {
      'rk': c.toBase64(rk),
      'dhs': c.toBase64(seed),
      'dhsPub': c.toBase64Url(pub),
      'dhr': c.toBase64Url(peerPub),
      'cks': c.toBase64(cks),
      'ckr': null,
      'ns': 0,
      'nr': 0,
      'sk': <String, dynamic>{},
    };
  }

  /// 自分の公開鍵だけを相手が知っている側（相手の最初の 1 通を待つ側）の最初の状態
  Future<Map<String, dynamic>> _drStartReceiver(
    List<int> sk,
    List<int> mySeed,
  ) async {
    final kp = await _x25519.newKeyPairFromSeed(mySeed);
    return {
      'rk': c.toBase64(sk),
      'dhs': c.toBase64(mySeed),
      'dhsPub': c.toBase64Url((await kp.extractPublicKey()).bytes),
      'dhr': null,
      'cks': null,
      'ckr': null,
      'ns': 0,
      'nr': 0,
      'sk': <String, dynamic>{},
    };
  }

  Future<Uint8List> _dh(SimpleKeyPair kp, List<int> pub) async =>
      Uint8List.fromList(
        await (await _x25519.sharedSecretKey(
          keyPair: kp,
          remotePublicKey: SimplePublicKey(pub, type: KeyPairType.x25519),
        )).extractBytes(),
      );

  /// 次に送る 1 通の鍵と、見出しに付ける自分の公開鍵
  Future<(Uint8List, String)> _drSendKey(SecretChat chat) async {
    final st = chat.dr!;
    final ck = c.fromBase64(st['cks'] as String);
    final mk = await _messageKey(ck);
    st['cks'] = c.toBase64(await _chainNext(ck));
    st['ns'] = (st['ns'] as num).toInt() + 1;
    // 使った鍵の元は、送る前に端末から消しておく
    await _save();
    return (mk, st['dhsPub'] as String);
  }

  /// 届いた 1 通を開く（見出しの相手の公開鍵が変わっていたら、鍵の交換をやり直す）。
  /// 開けたときだけ状態を進める（偽の見出しで状態を壊させない）
  Future<Map<String, dynamic>?> _drOpen(
    SecretChat chat,
    String iv,
    String headerPub,
    String ct,
  ) async {
    final st = chat.dr!;
    final sealed = c.Sealed(iv, ct);
    Future<Map<String, dynamic>?> tryKey(List<int> key) async {
      try {
        return await c.openJson(key, sealed);
      } catch (_) {
        return null;
      }
    }

    final skippedKeys = (st['sk'] as Map).cast<String, dynamic>();
    for (final e in [...skippedKeys.entries]) {
      if (!e.key.startsWith('$headerPub|')) continue;
      final body = await tryKey(c.fromBase64(e.value as String));
      if (body != null) {
        skippedKeys.remove(e.key);
        return body;
      }
    }

    // 試す順: いまの受け取りの鍵の元（同じ相手の公開鍵のとき）→ 新しい交換
    var ckr = st['ckr'] == null ? null : c.fromBase64(st['ckr'] as String);
    var nr = (st['nr'] as num).toInt();
    var rk = c.fromBase64(st['rk'] as String);
    var dhsSeed = c.fromBase64(st['dhs'] as String);
    var dhsPub = st['dhsPub'] as String;
    var cks = st['cks'] == null ? null : c.fromBase64(st['cks'] as String);
    var ns = (st['ns'] as num).toInt();
    final newSkipped = <String, String>{};
    final sameChain = st['dhr'] == headerPub && ckr != null;
    if (!sameChain) {
      // いまの鍵の元の続きは、少しだけ取っておく（前の向きの、まだ届いていない分）
      if (ckr != null && st['dhr'] != null) {
        var k = ckr;
        for (var i = 0; i < 16; i++) {
          newSkipped['${st['dhr']}|${nr + i}'] = c.toBase64(
            await _messageKey(k),
          );
          k = await _chainNext(k);
        }
      }
      final peerPub = c.fromBase64(headerPub);
      if (peerPub.length != 32) return null;
      final mine = await _x25519.newKeyPairFromSeed(dhsSeed);
      final (rk1, ckr1) = await _rootStep(rk, await _dh(mine, peerPub));
      final nextSeed = c.randomBytes(32);
      final next = await _x25519.newKeyPairFromSeed(nextSeed);
      final (rk2, cks2) = await _rootStep(rk1, await _dh(next, peerPub));
      rk = rk2;
      ckr = ckr1;
      nr = 0;
      dhsSeed = nextSeed;
      dhsPub = c.toBase64Url((await next.extractPublicKey()).bytes);
      cks = cks2;
      ns = 0;
    }
    var chain = ckr;
    final passed = <Uint8List>[];
    for (var i = 0; i < _drWindow; i++) {
      final mk = await _messageKey(chain);
      final body = await tryKey(mk);
      final nextChain = await _chainNext(chain);
      if (body != null) {
        for (var j = 0; j < passed.length; j++) {
          newSkipped['$headerPub|${nr + j}'] = c.toBase64(passed[j]);
        }
        skippedKeys.addAll(newSkipped);
        while (skippedKeys.length > _drMaxSkipped) {
          skippedKeys.remove(skippedKeys.keys.first);
        }
        st
          ..['rk'] = c.toBase64(rk)
          ..['dhs'] = c.toBase64(dhsSeed)
          ..['dhsPub'] = dhsPub
          ..['dhr'] = headerPub
          ..['cks'] = cks == null ? null : c.toBase64(cks)
          ..['ckr'] = c.toBase64(nextChain)
          ..['ns'] = ns
          ..['nr'] = nr + i + 1;
        // 交換し直したら、以前の方式の鍵はもう要らない
        chat.sendKey = null;
        chat.recvKey = null;
        return body;
      }
      passed.add(mk);
      chain = nextChain;
    }
    return null;
  }

  /// テスト用: 届いた暗号文を、この会話の今の状態で開いてみる（状態は進めない複製で）
  @visibleForTesting
  Future<Map<String, dynamic>?> openWithStateForTest(
    SecretChat chat,
    String iv,
    String ct,
  ) async {
    final copy = SecretChat.fromJson(
      (jsonDecode(jsonEncode(chat.toJson())) as Map).cast<String, dynamic>(),
    );
    return _openIncoming(copy, c.Sealed(iv, ct));
  }

  // ---- 鍵の順送り ----

  /// 最初に決めた鍵から、鍵の順送りの元を作る（両側で同じになる）。
  /// 相手も対応していれば、最初の鍵はもう要らないので捨てる
  Future<void> _startRatchet(SecretChat chat) async {
    if (chat.sendChain == null && chat.sendKey != null) {
      chat.sendChain = c.toBase64(await _chainStart(chat.sendKey!));
      chat.sendN = 0;
    }
    if (chat.recvChain == null && chat.recvKey != null) {
      chat.recvChain = c.toBase64(await _chainStart(chat.recvKey!));
      chat.recvN = 0;
    }
    if (chat.peerV2) {
      chat.sendKey = null;
      chat.recvKey = null;
    }
  }

  /// 次に送る 1 通の鍵。相手が対応していなければ、以前の形（最初の鍵）で送る
  Future<Uint8List> _nextSendKey(SecretChat chat) async {
    await _startRatchet(chat);
    final chain = chat.sendChain;
    if (!chat.peerV2 || chain == null) {
      return c.fromBase64(chat.sendKey!);
    }
    final bytes = c.fromBase64(chain);
    final key = await _messageKey(bytes);
    chat.sendChain = c.toBase64(await _chainNext(bytes));
    chat.sendN++;
    // 使った鍵の元は、送る前に端末から消しておく（送るのに失敗しても、同じ鍵は二度使わない）
    await _save();
    return key;
  }

  /// 届いた 1 通を開く。鍵の順送り → 飛ばした鍵 → 以前の形（最初の鍵）の順に試す
  Future<Map<String, dynamic>?> _openIncoming(
    SecretChat chat,
    c.Sealed sealed,
  ) async {
    final dot = sealed.iv.indexOf('.');
    if (dot > 0) {
      if (chat.dr == null) return null;
      return _drOpen(
        chat,
        sealed.iv.substring(0, dot),
        sealed.iv.substring(dot + 1),
        sealed.ct,
      );
    }
    final viaOld = await _openIncomingHash(chat, sealed);
    // 相手が鍵の交換のやり直しに対応していなかった（以前の方式で届いた）。ここからは以前の方式で話す
    if (viaOld != null && chat.dr != null && chat.dr!['dhr'] == null) {
      chat.dr = null;
    }
    return viaOld;
  }

  Future<Map<String, dynamic>?> _openIncomingHash(
    SecretChat chat,
    c.Sealed sealed,
  ) async {
    await _startRatchet(chat);
    Future<Map<String, dynamic>?> tryKey(List<int> key) async {
      try {
        return await c.openJson(key, sealed);
      } catch (_) {
        return null;
      }
    }

    final start = chat.recvChain;
    if (start != null) {
      var chain = c.fromBase64(start);
      final passed = <Uint8List>[];
      for (var i = 0; i < _ratchetWindow; i++) {
        final key = await _messageKey(chain);
        final body = await tryKey(key);
        final next = await _chainNext(chain);
        if (body != null) {
          for (var j = 0; j < passed.length; j++) {
            chat.skipped['${chat.recvN + j}'] = c.toBase64(passed[j]);
          }
          while (chat.skipped.length > _maxSkipped) {
            chat.skipped.remove(chat.skipped.keys.first);
          }
          chat.recvChain = c.toBase64(next);
          chat.recvN += i + 1;
          // 相手は鍵の順送りに切り替えた。以前の形の受け取りの鍵は、もう要らない
          chat.recvKey = null;
          chat.peerV2 = true;
          chat.sendKey = null;
          return body;
        }
        passed.add(key);
        chain = next;
      }
    }
    for (final e in [...chat.skipped.entries]) {
      final body = await tryKey(c.fromBase64(e.value));
      if (body != null) {
        chat.skipped.remove(e.key);
        return body;
      }
    }
    final old = chat.recvKey;
    if (old != null) return tryKey(c.fromBase64(old));
    return null;
  }

  // ---- 送る・受け取る ----

  Future<void> _post(
    SecretChat chat,
    Map<String, dynamic> body, {
    int minimum = 4096,
  }) async {
    if (chat.waiting) {
      throw ApiException(0, 'waiting', '相手が承認するまで送れません');
    }
    // 鍵の順送りに対応していることを、毎回相手に知らせる（相手が対応したら、そこから切り替わる）
    body['v2'] = true;
    // ふつうの長さのメッセージは、すべて同じ 4KB にそろえる（中継から長さで見分けられない）。
    // それより長いものは、中継の上限（暗号文 64KB）に掛からない範囲で段にそろえる
    Map<String, dynamic> wire;
    if (chat.dr != null) {
      // 見出し（自分のいまの公開鍵）は、暗号文の iv の後ろに付ける
      final (mk, pub) = await _drSendKey(chat);
      final sealed = await c.sealJson(
        mk,
        body,
        limit: 46 * 1024,
        minimum: minimum,
      );
      wire = {'iv': '${sealed.iv}.$pub', 'ct': sealed.ct};
    } else {
      final sealed = await c.sealJson(
        await _nextSendKey(chat),
        body,
        limit: 46 * 1024,
        minimum: minimum,
      );
      wire = sealed.toJson();
    }
    try {
      await api.post(
        '/api/relay/boxes/${chat.peerBox}/send',
        wire,
        auth: false,
      );
    } on ApiException catch (err) {
      if (err.code == 'gone') {
        chat.closed = true;
        await _save();
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> send(SecretChat chat, String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    if (t.length > maxSecretText) {
      throw ApiException(0, 'too_long', '$maxSecretText 文字までです');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _id(12);
    _active();
    await _post(chat, {
      'k': 'msg',
      'id': id,
      't': t,
      'at': now,
      'tm': chat.timer,
    });
    _append(
      chat,
      SecretMessage(
        id: id,
        mine: true,
        text: t,
        at: now,
        expiresAt: chat.timer > 0 ? now + chat.timer * 1000 : null,
      ),
    );
    await _save();
    notifyListeners();
  }

  /// 画像を送る（[jpeg] は secret_image.dart で小さくして、撮影場所などを消したもの）
  Future<void> sendImage(
    SecretChat chat,
    Uint8List jpeg, {
    void Function(int done, int total)? onProgress,
  }) async {
    final used = (jpeg.length + _partBytes - 1) ~/ _partBytes;
    if (used == 0 || used > _imageParts) {
      throw ApiException(0, 'too_large', '画像が大きすぎて送れません');
    }
    const count = _imageParts;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _id(12);
    _active();
    onProgress?.call(0, count);
    try {
      for (var n = 0; n < count; n++) {
        final from = n * _partBytes < jpeg.length
            ? n * _partBytes
            : jpeg.length;
        final end = (n + 1) * _partBytes;
        await _post(chat, {
          'k': 'part',
          'id': id,
          'n': n,
          'of': count,
          // 画像が終わった後の欠片は空（暗号化の前に同じ大きさへ詰めるので、外からは見分けられない）
          'd': c.toBase64(
            jpeg.sublist(from, end > jpeg.length ? jpeg.length : end),
          ),
          'at': now,
          'tm': chat.timer,
        }, minimum: _partPadded);
        onProgress?.call(n + 1, count);
      }
    } catch (_) {
      // 途中で止まったら、相手の端末に残った欠片を捨ててもらう
      try {
        await _post(chat, {'k': 'unsend', 'id': _id(12), 'target': id});
      } catch (_) {}
      rethrow;
    }
    await _storeImage(id, jpeg);
    _append(
      chat,
      SecretMessage(
        id: id,
        mine: true,
        text: '',
        stored: true,
        at: now,
        expiresAt: chat.timer > 0 ? now + chat.timer * 1000 : null,
      ),
    );
    await _save();
    notifyListeners();
  }

  /// 自分が送ったメッセージ（画像も）の送信を取り消す。相手の端末からも消える
  Future<void> unsend(SecretChat chat, SecretMessage message) async {
    if (!message.mine || message.system) return;
    await _post(chat, {
      'k': 'unsend',
      'id': _id(12),
      'target': message.id,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    _replaceWithNote(chat, message.id, 'メッセージの送信を取り消しました');
    await _save();
    notifyListeners();
  }

  /// メッセージを、同じ場所の小さな知らせに置き換える（中身は消す）
  bool _replaceWithNote(SecretChat chat, String id, String note, {bool? mine}) {
    final i = chat.messages.indexWhere(
      (m) => m.id == id && !m.system && (mine == null || m.mine == mine),
    );
    if (i < 0) return false;
    _forgetImage(chat.messages[i]);
    chat.messages[i] = SecretMessage(
      id: _id(8),
      mine: false,
      system: true,
      text: note,
      at: chat.messages[i].at,
    );
    return true;
  }

  Future<void> setTimer(SecretChat chat, int seconds) async {
    await _post(chat, {
      'k': 'timer',
      'v': seconds,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    chat.timer = seconds;
    _append(
      chat,
      _system('自動で消える時間を「${secretTimers[seconds] ?? '$seconds 秒'}」にしました'),
    );
    await _save();
    notifyListeners();
  }

  /// 会話を終える（相手にも知らせ、受け箱を消し、この端末の記録も消す）
  Future<void> remove(SecretChat chat) async {
    if (!chat.closed) {
      try {
        await _post(chat, {
          'k': 'bye',
          'at': DateTime.now().millisecondsSinceEpoch,
        });
      } catch (_) {}
    }
    try {
      await api.post('/api/relay/boxes/${chat.myBox}/close', {
        'key': chat.myBoxKey,
      }, auth: false);
    } catch (_) {}
    for (final m in chat.messages) {
      _forgetImage(m);
    }
    chats.remove(chat);
    await _save();
    notifyListeners();
  }

  /// 会話を画面に出したとき。読んだメッセージの「自動で消える」時間をここから数え始める
  void markRead(SecretChat chat) {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = chat.unread != 0;
    chat.unread = 0;
    for (final m in chat.messages) {
      if (!m.mine && m.ttl > 0 && m.expiresAt == null) {
        m.expiresAt = now + m.ttl * 1000;
        changed = true;
      }
    }
    if (!changed) return;
    unawaited(_save());
    notifyListeners();
  }

  SecretMessage _system(String text) => SecretMessage(
    id: _id(8),
    mine: false,
    system: true,
    text: text,
    at: DateTime.now().millisecondsSinceEpoch,
  );

  void _append(SecretChat chat, SecretMessage m) {
    chat.messages.add(m);
    if (chat.messages.length > _maxMessages) {
      final drop = chat.messages.length - _maxMessages;
      for (final old in chat.messages.take(drop)) {
        _forgetImage(old);
      }
      chat.messages.removeRange(0, drop);
    }
  }

  Future<void> sync() async {
    if (_dek == null || _syncing) return;
    _syncing = true;
    var changed = _dropExpired();
    try {
      for (final invite in [...invites]) {
        try {
          if (await _takeInvite(invite)) changed = true;
        } on ApiException catch (err) {
          if (err.status == 404) {
            invites.remove(invite);
            changed = true;
          }
        }
      }
      try {
        if (await _fetchInbox()) changed = true;
      } catch (_) {}
      for (final chat in [...chats]) {
        if (chat.closed) continue;
        if (await _fetch(chat)) changed = true;
      }
    } catch (_) {
      // 電波が無いときは次の回にまた試す
    } finally {
      _syncing = false;
    }
    if (changed) {
      await _save();
      notifyListeners();
    }
  }

  /// 画像の欠片を受け取る。全部そろったら画像のメッセージにする（そろったら true）
  Future<bool> _takePart(
    SecretChat chat,
    Map<String, dynamic> body,
    int now,
  ) async {
    final id = body['id'];
    final n = body['n'];
    final of = body['of'];
    final d = body['d'];
    if (id is! String || n is! int || of is! int || d is! String) return false;
    if (of < 1 || of > _maxParts || n < 0 || n >= of) return false;
    if (d.length > _partBytes * 2) return false;
    final entry = chat.parts.putIfAbsent(
      id,
      () => {
        'of': of,
        'at': now,
        'tm': (body['tm'] as num?)?.toInt() ?? 0,
        'd': List<String?>.filled(of, null),
      },
    );
    if (entry['of'] != of) return false;
    final pieces = (entry['d'] as List).cast<String?>().toList();
    pieces[n] = d;
    entry['d'] = pieces;
    if (pieces.any((p) => p == null)) return false;
    chat.parts.remove(id);
    final bytes = c.concatBytes([for (final p in pieces) c.fromBase64(p!)]);
    final timer = (entry['tm'] as num?)?.toInt() ?? 0;
    var stored = true;
    try {
      await _storeImage(id, bytes);
    } catch (_) {
      stored = false; // 置けなかったときは、届いたことだけ残す
    }
    _append(
      chat,
      SecretMessage(
        id: id,
        mine: false,
        text: stored ? '' : '（画像をこの端末に保存できませんでした）',
        stored: stored,
        at: now,
        ttl: timer > 0 ? timer : 0,
      ),
    );
    return true;
  }

  Future<bool> _fetch(SecretChat chat) async {
    Map<String, dynamic> res;
    try {
      res = await api.post('/api/relay/boxes/${chat.myBox}/fetch', {
        'key': chat.myBoxKey,
      }, auth: false);
    } on ApiException catch (err) {
      if (err.status == 404) {
        chat.closed = true;
        return true;
      }
      rethrow;
    }
    final items = (res['items'] as List?) ?? const [];
    if (items.isEmpty) return false;
    final ack = <String>[];
    for (final raw in items) {
      final item = (raw as Map).cast<String, dynamic>();
      final relayId = item['id'] as String;
      ack.add(relayId);
      final body = await _openIncoming(
        chat,
        c.Sealed(item['iv'] as String, item['ct'] as String),
      );
      if (body == null) continue; // 開けないもの（壊れた・別の鍵）は捨てる
      if (body['v2'] == true && !chat.peerV2) {
        // 相手のアプリも対応した。ここから送るのも鍵の順送りにする
        chat.peerV2 = true;
        await _startRatchet(chat);
      }
      final msgId = body['k'] == 'part'
          ? '${body['id']}#${body['n']}'
          : (body['id'] as String?) ?? relayId;
      if (chat.seen.contains(msgId)) continue;
      chat.seen.add(msgId);
      if (chat.seen.length > 500) {
        chat.seen.removeRange(0, chat.seen.length - 500);
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      switch (body['k']) {
        case 'msg':
          final timer = (body['tm'] as num?)?.toInt() ?? 0;
          final text = (body['t'] as String? ?? '');
          _append(
            chat,
            SecretMessage(
              id: msgId,
              mine: false,
              text: text.length > maxSecretText
                  ? text.substring(0, maxSecretText)
                  : text,
              at: now,
              ttl: timer > 0 ? timer : 0,
            ),
          );
          chat.unread++;
        case 'timer':
          final v = (body['v'] as num?)?.toInt() ?? 0;
          chat.timer = secretTimers.containsKey(v) ? v : 0;
          _append(
            chat,
            _system('相手が自動で消える時間を「${secretTimers[chat.timer]}」にしました'),
          );
        case 'part':
          if (await _takePart(chat, body, now)) chat.unread++;
        case 'unsend':
          final target = body['target'];
          if (target is String) {
            chat.parts.remove(target);
            if (_replaceWithNote(
              chat,
              target,
              '相手がメッセージの送信を取り消しました',
              mine: false,
            )) {
              chat.unread++;
            }
          }
        case 'hello':
          final box = body['box'];
          if (chat.waiting && box is String && box.isNotEmpty) {
            chat.peerBox = box;
            chat.peerName = _cleanName(body['name']);
            _append(chat, _system('相手が承認しました。話せます'));
            chat.unread++;
          }
        case 'bye':
          chat.closed = true;
          _append(chat, _system('相手がこの会話を終えました'));
      }
    }
    // 端末に保存してから、サーバーに「受け取った」と伝えて消してもらう
    await _save();
    await api.post('/api/relay/boxes/${chat.myBox}/fetch', {
      'key': chat.myBoxKey,
      'ack': ack,
    }, auth: false);
    if (chat.closed) {
      try {
        await api.post('/api/relay/boxes/${chat.myBox}/close', {
          'key': chat.myBoxKey,
        }, auth: false);
      } catch (_) {}
    }
    return true;
  }
}

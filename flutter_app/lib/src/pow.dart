library;

// 作業量の証明（プルーフ・オブ・ワーク）。新規登録・シークレットチャットの受け箱づくり・削除の申請の前に、
// サーバーから問題をもらって 1 秒ほど計算する。サーバーは「誰が送ったか（IP アドレス）」を覚えずに、
// 大量の悪用だけを止められる。計算は端末の中だけで、送るのは答えの数字だけ

import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';

/// この操作に作業量の証明が要るか（要るなら用途の名前）
String? powPurposeFor(String method, String path) {
  if (method != 'POST') return null;
  return switch (path) {
    '/api/auth/register' => 'register',
    // ログイン前の重い計算の入り口。ふだんサーバーは問題を出さない（0 ビット）。混んでいるときだけ解く
    '/api/auth/params' ||
    '/api/auth/login' ||
    '/api/auth/resend' ||
    '/api/auth/recovery/begin' ||
    '/api/auth/recovery/finish' => 'login',
    '/api/relay/boxes' || '/api/relay/invites' => 'relay',
    '/api/support/delete-request' => 'support',
    _ => null,
  };
}

int leadingZeroBits(List<int> hash) {
  var n = 0;
  for (final b in hash) {
    if (b == 0) {
      n += 8;
      continue;
    }
    var v = b;
    while (v & 0x80 == 0) {
      n += 1;
      v <<= 1;
    }
    break;
  }
  return n;
}

bool _ok(String challenge, int n, int bits) {
  final hash = const DartSha256().hashSync(utf8.encode('$challenge~$n')).bytes;
  return leadingZeroBits(hash) >= bits;
}

String _solveAll(List<Object> args) {
  final challenge = args[0] as String;
  final bits = args[1] as int;
  for (var n = 0; ; n++) {
    if (_ok(challenge, n, bits)) return '$n';
  }
}

/// 問題を解いて、付ける答え（`challenge~answer`）を返す
Future<String> solvePow(String challenge, int bits) async {
  if (!kIsWeb) {
    // アプリは別の糸で計算する（画面が固まらない）
    return compute(_solveAll, <Object>[challenge, bits]);
  }
  // ブラウザは少しずつ計算して、合間に画面を動かす
  for (var n = 0; ; n++) {
    if (_ok(challenge, n, bits)) return '$n';
    if (n % 4000 == 3999) await Future<void>.delayed(Duration.zero);
  }
}

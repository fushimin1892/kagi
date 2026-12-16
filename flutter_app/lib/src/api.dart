library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:http/http.dart' as http;

import 'kagi_http.dart';
import 'pow.dart';
import 'tor.dart';

class ApiException implements Exception {
  ApiException(this.status, this.code, this.message);

  final int status;
  final String code;
  final String message;

  bool get worthRetrying => status == 0 || status == 429 || status >= 500;

  @override
  String toString() => message;
}

class KagiApi {
  KagiApi({http.Client? client}) : _client = client ?? createKagiHttpClient();

  final http.Client _client;

  String _baseUrl = '';

  String? token;

  /// ログインが使えなくなったとき（アカウント削除・ログアウトさせられた・期限切れ）に呼ばれる
  void Function(ApiException error)? onSessionLost;

  static const _sessionLostCodes = {
    'no_token',
    'bad_token',
    'expired',
    'no_user',
  };

  // 送ったときのトークンが今も使われている場合だけ知らせる。
  // ログアウト後に届いた古い応答で、新しいログインを消さないため
  void _checkSessionLost(int status, String code, String? sentToken) {
    if (status != 401 || sentToken == null || sentToken != token) return;
    if (!_sessionLostCodes.contains(code)) return;
    onSessionLost?.call(ApiException(status, code, 'ログインが無効になりました'));
  }

  String get baseUrl => _baseUrl;

  set baseUrl(String value) {
    final normalized = normalizeServerUrl(value);
    if (normalized == null) {
      throw ApiException(0, 'bad_url', 'HTTPS のサーバーアドレスを入力してください。');
    }
    _baseUrl = normalized;
  }

  Map<String, String> authHeaders() =>
      token == null ? {} : {'authorization': 'Bearer $token'};

  static String? normalizeServerUrl(
    String? input, {
    bool allowLocalHttp = kDebugMode,
  }) {
    var url = (input ?? '').trim();
    if (url.isEmpty) return null;
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(url)) {
      url = 'https://$url';
    }
    url = url.replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(url);
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        (parsed.path.isNotEmpty && parsed.path != '/')) {
      return null;
    }
    final loopback =
        parsed.host == 'localhost' ||
        parsed.host == '127.0.0.1' ||
        parsed.host == '::1';
    final address = parsed.host.split('.').map(int.tryParse).toList();
    final privateLan =
        address.length == 4 &&
        address.every((part) => part != null && part >= 0 && part <= 255) &&
        (address[0] == 10 ||
            (address[0] == 192 && address[1] == 168) ||
            (address[0] == 172 && address[1]! >= 16 && address[1]! <= 31));
    if (parsed.scheme != 'https' &&
        !(parsed.scheme == 'http' &&
            (loopback || (allowLocalHttp && privateLan)))) {
      return null;
    }
    return parsed.origin;
  }

  Uri _uri(String path, [String? base]) =>
      Uri.parse('${base ?? _baseUrl}$path');

  // 作業量の証明が要る操作なら、先に問題をもらって解いた答えを付ける。
  // 期限切れなどで断られたら（428）、1 度だけ解き直す
  Future<dynamic> _send(
    String method,
    String path, {
    Object? json,
    String? body,
    Uint8List? bytes,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 30),
    bool auth = true,
    String? base,
  }) async {
    final purpose = powPurposeFor(method, path);
    Future<dynamic> send(Map<String, String>? extra) => _sendOnce(
      method,
      path,
      json: json,
      body: body,
      bytes: bytes,
      headers: {...?headers, ...?extra},
      timeout: timeout,
      auth: auth,
      base: base,
    );
    if (purpose == null) return send(null);
    for (var attempt = 0; ; attempt++) {
      try {
        return await send(await _powHeader(purpose, base));
      } on ApiException catch (err) {
        if (err.code != 'pow_required' || attempt >= 1) rethrow;
      }
    }
  }

  Future<Map<String, String>> _powHeader(String purpose, String? base) async {
    // 問題をもらうのにログインの印は要らない（付けると、断られたときに「ログインが切れた」と誤って知らせる）
    final q = (await _sendOnce(
      'GET',
      '/api/pow?for=$purpose',
      base: base,
      auth: false,
    )) as Map<String, dynamic>;
    final bits = (q['bits'] as num?)?.toInt() ?? 0;
    final challenge = q['challenge'] as String? ?? '';
    if (bits <= 0 || challenge.isEmpty) return const {};
    return {'x-kagi-pow': '$challenge~${await solvePow(challenge, bits)}'};
  }

  Future<dynamic> _sendOnce(
    String method,
    String path, {
    Object? json,
    String? body,
    Uint8List? bytes,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 30),
    bool auth = true,
    String? base,
  }) async {
    if (_baseUrl.isEmpty) {
      throw ApiException(0, 'no_server', 'サーバーが設定されていません');
    }

    final sentToken = auth ? token : null;
    final requestHeaders = <String, String>{
      if (auth) ...authHeaders(),
      ...?headers,
    };
    String? payload = body;
    if (json != null) {
      requestHeaders['content-type'] = 'application/json';
      payload = jsonEncode(json);
    }

    http.Response response;
    try {
      final request = http.Request(method, _uri(path, base))
        ..headers.addAll(requestHeaders);
      if (bytes != null) {
        request.bodyBytes = bytes;
      } else if (payload != null) {
        request.body = payload;
      }
      response = await (() async {
        final streamed = await _client.send(request);
        return http.Response.fromStream(streamed);
        // Tor を通すと 1 回ごとのやり取りが遅いので、待つ時間を 2 倍にする
      })().timeout(KagiTor.active ? timeout * 2 : timeout);
    } on TimeoutException {
      throw ApiException(0, 'timeout', 'サーバーが応答しません');
    } catch (_) {
      throw ApiException(0, 'network', 'サーバーに接続できません。電波の良い所でもう一度お試しください。');
    }

    dynamic decoded;
    if (response.body.isNotEmpty) {
      try {
        decoded = jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        decoded = null;
      }
    }

    if (response.statusCode >= 400) {
      final map = decoded is Map<String, dynamic> ? decoded : const {};
      final code = (map['error'] as String?) ?? 'http_error';
      _checkSessionLost(response.statusCode, code, sentToken);
      throw ApiException(
        response.statusCode,
        code,
        (map['message'] as String?) ?? 'サーバーエラー (${response.statusCode})',
      );
    }
    return decoded;
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Duration timeout = const Duration(seconds: 30),
  }) async =>
      (await _send('GET', path, timeout: timeout)) as Map<String, dynamic>;

  Future<Map<String, dynamic>> post(
    String path,
    Object? json, {
    Duration timeout = const Duration(seconds: 30),
    bool auth = true,
  }) async =>
      (await _send('POST', path, json: json, timeout: timeout, auth: auth))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> put(
    String path,
    Object? json, {
    Duration timeout = const Duration(seconds: 30),
  }) async =>
      (await _send('PUT', path, json: json, timeout: timeout))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> delete(
    String path, {
    Duration timeout = const Duration(seconds: 30),
  }) async =>
      (await _send('DELETE', path, timeout: timeout)) as Map<String, dynamic>;

  /// 動画の 1 かけらを送る。速い入り口があればそちらへ送り、つながらなければ普通の入り口へ送り直す
  Future<Map<String, dynamic>> putChunkBytes(
    String videoId,
    int index,
    Uint8List cipher,
  ) async {
    Future<Map<String, dynamic>> put(String? base) async => (await _send(
      'PUT',
      '/api/videos/$videoId/chunk',
      bytes: cipher,
      headers: {
        'content-type': 'application/octet-stream',
        'x-chunk-index': '$index',
      },
      timeout: const Duration(minutes: 2),
      base: base,
    )) as Map<String, dynamic>;

    final fast = _mediaUsable ? _mediaBaseUrl : null;
    if (fast != null) {
      try {
        return await put(fast);
      } on ApiException catch (err) {
        final unreachable =
            err.status == 0 ||
            err.status >= 500 ||
            (err.status == 404 && err.code == 'http_error');
        if (!unreachable) rethrow;
        _mediaDownUntil = DateTime.now().add(const Duration(minutes: 5));
      }
    }
    return put(null);
  }

  /// 動画データだけを取りに行く速い入り口（サーバーが /api/videos で知らせる）。
  /// つながらなかったときは、しばらく普通の入り口（_baseUrl）に戻す
  String? _mediaBaseUrl;
  DateTime? _mediaDownUntil;

  set mediaBaseUrl(String? url) {
    final u = url == null ? null : Uri.tryParse(url);
    _mediaBaseUrl =
        (u != null &&
            u.scheme == 'https' &&
            u.host.isNotEmpty &&
            u.path.isEmpty)
        ? url
        : null;
  }

  bool get _mediaUsable {
    final until = _mediaDownUntil;
    return _mediaBaseUrl != null &&
        (until == null || DateTime.now().isAfter(until));
  }

  String videoDataUrl(String videoId) =>
      '${_mediaUsable ? _mediaBaseUrl : _baseUrl}/api/videos/$videoId/data';

  /// 普通の入り口から取るときの URL（Service Worker が速い入り口に失敗したときに使う）
  String videoDataBaseUrl(String videoId) =>
      '$_baseUrl/api/videos/$videoId/data';

  /// 速い入り口の URL なら、普通の入り口の同じ URL を返す（しばらく速い入り口を使わない）
  String? videoDataFallback(String url) {
    final media = _mediaBaseUrl;
    if (media == null || _baseUrl.isEmpty || !url.startsWith('$media/')) {
      return null;
    }
    _mediaDownUntil = DateTime.now().add(const Duration(minutes: 5));
    return '$_baseUrl${url.substring(media.length)}';
  }

  Future<Uint8List> fetchRange(String url, int start, int end) async {
    try {
      return await _fetchRange(url, start, end);
    } on ApiException catch (err) {
      final alt = (err.status == 0 || err.status >= 500)
          ? videoDataFallback(url)
          : null;
      if (alt == null) rethrow;
      return _fetchRange(alt, start, end);
    } catch (_) {
      final alt = videoDataFallback(url);
      if (alt == null) rethrow;
      return _fetchRange(alt, start, end);
    }
  }

  Future<Uint8List> _fetchRange(String url, int start, int end) async {
    final sentToken = token;
    final response = await _client
        .get(
          Uri.parse(url),
          headers: {...authHeaders(), 'Range': 'bytes=$start-$end'},
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 206 && response.statusCode != 200) {
      var code = '';
      String? message;
      try {
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        if (body is Map && body['error'] is String) {
          code = body['error'] as String;
        }
        if (body is Map && body['message'] is String) {
          message = body['message'] as String;
        }
      } catch (_) {}
      if (response.statusCode == 401) _checkSessionLost(401, code, sentToken);
      throw ApiException(
        response.statusCode,
        code.isEmpty ? 'range_failed' : code,
        code == 'traffic_limit' && message != null
            ? message
            : '暗号文を取得できませんでした (${response.statusCode})',
      );
    }
    return response.bodyBytes;
  }

  Future<Map<String, dynamic>> health(
    String url, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    try {
      final response = await _client
          .get(Uri.parse('$url/api/health'))
          .timeout(timeout);
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (response.statusCode != 200 || data is! Map || data['ok'] != true) {
        throw ApiException(0, 'not_kagi', 'このアドレスの Kagi サーバーに繋がりません。');
      }
      return data.cast<String, dynamic>();
    } on TimeoutException {
      throw ApiException(0, 'timeout', '応答がありません。URL と同じネットワークにいるか確認してください。');
    } on ApiException {
      rethrow;
    } catch (_) {
      throw ApiException(0, 'network', 'このアドレスの Kagi サーバーに繋がりません。');
    }
  }

  /// 通信量の偽装: 読み捨てのやり取りを 1 回する（アカウントの印は付けない。失敗しても気にしない）
  Future<void> cover(Uint8List body) async {
    if (_baseUrl.isEmpty) return;
    try {
      await _client
          .post(
            Uri.parse('$_baseUrl/api/cover'),
            body: body,
            headers: {'content-type': 'application/octet-stream'},
          )
          .timeout(Duration(seconds: KagiTor.active ? 60 : 20));
    } catch (_) {}
  }

  void close() => _client.close();
}

final api = KagiApi();

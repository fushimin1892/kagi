library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api.dart' show api;
import 'cipher_store.dart';
import 'crypto.dart' as c;
import 'kagi_http.dart';

const int _cacheChunks = 6;

const int _fetchBatch = 2;

const int _readAheadChunks = 12;

// 先読みを何本並べて取るか（1 本の接続の速さは遠いサーバーだと頭打ちになるため）
const int _aheadLanes = 3;

class _CacheEntry {
  _CacheEntry(this.index, this.bytes);

  final int index;
  final Uint8List bytes;
}

class StreamSource {
  StreamSource({
    required this.id,
    required this.upstreamUrl,
    required this.headers,
    required this.fileKey,
    required this.fileNonce,
    required this.totalSize,
    required this.chunkSize,
    required this.chunks,
    required this.mimeType,
    this.cacheKey,
  });

  final String id;
  final String upstreamUrl;
  final Map<String, String> headers;
  final List<int> fileKey;
  final List<int> fileNonce;
  final int totalSize;
  final int chunkSize;
  final int chunks;
  final String mimeType;

  final String? cacheKey;

  bool prefetching = false;

  final List<_CacheEntry> _cache = [];

  Uint8List? cached(int index) {
    for (var i = 0; i < _cache.length; i++) {
      if (_cache[i].index == index) {
        final entry = _cache.removeAt(i);
        _cache.add(entry);
        return entry.bytes;
      }
    }
    return null;
  }

  void put(int index, Uint8List bytes) {
    if (cached(index) != null) return;
    _cache.add(_CacheEntry(index, bytes));
    while (_cache.length > _cacheChunks) {
      _cache.removeAt(0);
    }
  }

  void clear() => _cache.clear();
}

class MediaStreamServer {
  MediaStreamServer._(this._server, this._client) {
    _server.listen(_handle, onError: (_) {}, cancelOnError: false);
  }

  final HttpServer _server;
  final http.Client _client;
  final Map<String, StreamSource> _sources = {};

  final Map<String, Future<Uint8List>> _inFlight = {};

  bool _closed = false;

  static MediaStreamServer? _instance;

  static Future<MediaStreamServer> instance() async {
    final existing = _instance;
    if (existing != null && !existing._closed) return existing;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    final created = MediaStreamServer._(server, createKagiHttpClient());
    _instance = created;
    return created;
  }

  static Future<void> shutdown() async {
    final existing = _instance;
    _instance = null;
    if (existing != null) await existing.close();
  }

  int get port => _server.port;

  String publish(StreamSource source) {
    _sources[source.id] = source;
    return 'http://127.0.0.1:${_server.port}/v/${source.id}';
  }

  void unpublish(String id) {
    _sources.remove(id)?.clear();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final s in _sources.values) {
      s.clear();
    }
    _sources.clear();
    _inFlight.clear();
    _cipherInFlight.clear();
    _client.close();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (!req.connectionInfo!.remoteAddress.isLoopback) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }

      final segments = req.uri.pathSegments;
      final source = segments.length == 2 && segments[0] == 'v'
          ? _sources[segments[1]]
          : null;
      if (source == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }

      final range = _parseRange(
        req.headers.value(HttpHeaders.rangeHeader),
        source.totalSize,
      );

      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, source.mimeType)
        ..set(HttpHeaders.cacheControlHeader, 'no-store');

      if (range != null && !range.satisfiable) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set('content-range', 'bytes */${source.totalSize}');
        await res.close();
        return;
      }

      final start = range?.start ?? 0;
      final end = range?.end ?? source.totalSize - 1;
      final partial = range != null;

      if (req.method != 'HEAD') {
        try {
          await _chunk(source, start ~/ source.chunkSize);
        } catch (_) {
          res.statusCode = HttpStatus.badGateway;
          res.headers.set(
            HttpHeaders.contentTypeHeader,
            'text/plain; charset=utf-8',
          );
          res.write('復号できませんでした');
          await res.close();
          return;
        }
      }

      res.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
      if (partial) {
        res.headers.set(
          'content-range',
          'bytes $start-$end/${source.totalSize}',
        );
      }
      res.headers.set(
        HttpHeaders.contentLengthHeader,
        (end - start + 1).toString(),
      );
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      await _writeRange(res, source, start, end);
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  static _Range? _parseRange(String? header, int totalSize) {
    if (header == null || !header.startsWith('bytes=')) return null;
    final spec = header.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash < 0) return null;
    final head = spec.substring(0, dash);
    final tail = spec.substring(dash + 1);

    int start;
    int end;
    if (head.isEmpty) {
      final want = int.tryParse(tail);
      if (want == null) return null;
      if (want <= 0) return const _Range.unsatisfiable();
      start = want >= totalSize ? 0 : totalSize - want;
      end = totalSize - 1;
    } else {
      final from = int.tryParse(head);
      if (from == null) return null;
      start = from;
      end = int.tryParse(tail) ?? totalSize - 1;
    }
    if (start >= totalSize) return const _Range.unsatisfiable();
    if (end >= totalSize) end = totalSize - 1;
    if (start > end) return const _Range.unsatisfiable();
    return _Range(start, end);
  }

  Future<void> _writeRange(
    HttpResponse res,
    StreamSource source,
    int start,
    int end,
  ) async {
    final first = start ~/ source.chunkSize;
    final last = end ~/ source.chunkSize;

    for (var i = first; i <= last; i++) {
      final plain = await _chunk(source, i);
      final chunkStart = i * source.chunkSize;
      final from = i == first ? start - chunkStart : 0;
      final to = i == last ? end - chunkStart : plain.length - 1;
      if (from > to || from >= plain.length) continue;
      res.add(
        Uint8List.sublistView(
          plain,
          from,
          to + 1 > plain.length ? plain.length : to + 1,
        ),
      );
      await res.flush();
    }
  }

  Future<Uint8List> _chunk(StreamSource source, int index) async {
    final hit = source.cached(index);
    if (hit != null) return hit;

    final key = '${source.id}#$index';
    final running = _inFlight[key];
    if (running != null) return running;

    final future = _fetchAndDecrypt(source, index);
    _inFlight[key] = future;
    try {
      final plain = await future;
      _readAhead(source, index + _fetchBatch);
      return plain;
    } finally {
      _inFlight.remove(key);
    }
  }

  void _readAhead(StreamSource source, int from) {
    if (source.cacheKey == null || source.prefetching) return;
    final end = from + _readAheadChunks - 1 < source.chunks - 1
        ? from + _readAheadChunks - 1
        : source.chunks - 1;
    if (from > end) return;
    source.prefetching = true;
    () async {
      try {
        final groups = <(int, int)>[
          for (var at = from; at <= end; at += 3)
            (at, at + 2 < end ? at + 2 : end),
        ];
        var next = 0;
        Future<void> lane() async {
          while (next < groups.length) {
            if (_closed || !_sources.containsKey(source.id)) return;
            final (a, b) = groups[next++];
            await _ciphers(source, a, b);
          }
        }

        await Future.wait([for (var i = 0; i < _aheadLanes; i++) lane()]);
      } catch (_) {
      } finally {
        source.prefetching = false;
      }
    }();
  }

  final Map<String, Future<Uint8List>> _cipherInFlight = {};

  Future<List<Uint8List>> _ciphers(
    StreamSource source,
    int from,
    int to,
  ) async {
    final out = List<Uint8List?>.filled(to - from + 1, null);
    final key = source.cacheKey;
    String flightKey(int i) => '${source.id}#$i';

    for (var i = from; i <= to; i++) {
      if (_cipherInFlight.containsKey(flightKey(i))) continue;
      if (key != null) out[i - from] = CipherStore.read(key, i);
    }

    var runStart = -1;
    for (var i = from; i <= to + 1; i++) {
      final need =
          i <= to &&
          out[i - from] == null &&
          !_cipherInFlight.containsKey(flightKey(i));
      if (need && runStart < 0) runStart = i;
      if (!need && runStart >= 0) {
        _fetchRun(source, runStart, i - 1, flightKey);
        runStart = -1;
      }
    }

    for (var i = from; i <= to; i++) {
      if (out[i - from] != null) continue;
      final pending = _cipherInFlight[flightKey(i)];
      if (pending == null) {
        throw HttpException('チャンク $i を取得できませんでした');
      }
      out[i - from] = await pending;
    }
    return out.cast<Uint8List>();
  }

  void _fetchRun(
    StreamSource source,
    int first,
    int last,
    String Function(int) flightKey,
  ) {
    final firstRange = c.chunkRange(first, source.chunkSize, source.totalSize);
    final lastRange = c.chunkRange(last, source.chunkSize, source.totalSize);
    final whole = _fetch(
      source,
      firstRange.start,
      lastRange.start + lastRange.length - 1,
    );
    for (var i = first; i <= last; i++) {
      final k = flightKey(i);
      final piece = whole.then((cipher) {
        final range = c.chunkRange(i, source.chunkSize, source.totalSize);
        final offset = range.start - firstRange.start;
        if (offset + range.length > cipher.length) {
          throw HttpException('チャンク $i の暗号文が足りません');
        }
        final bytes = Uint8List.fromList(
          cipher.sublist(offset, offset + range.length),
        );
        final cacheKey = source.cacheKey;
        if (cacheKey != null) CipherStore.write(cacheKey, i, bytes);
        return bytes;
      });
      _cipherInFlight[k] = piece;
      piece.then((_) {}, onError: (_) {}).whenComplete(() {
        if (identical(_cipherInFlight[k], piece)) _cipherInFlight.remove(k);
      });
    }
  }

  Future<Uint8List> _fetchAndDecrypt(StreamSource source, int index) async {
    final lastWanted = (index + _fetchBatch - 1) < source.chunks - 1
        ? index + _fetchBatch - 1
        : source.chunks - 1;

    final ciphers = await _ciphers(source, index, lastWanted);

    Uint8List? wanted;
    for (var i = index; i <= lastWanted; i++) {
      final slice = ciphers[i - index];

      final known = source.cached(i);
      if (known != null) {
        if (i == index) wanted = known;
        continue;
      }
      final plain = await c.decryptChunk(
        source.fileKey,
        source.fileNonce,
        i,
        slice,
      );
      source.put(i, plain);
      if (i == index) wanted = plain;
    }

    if (wanted == null) {
      throw HttpException('チャンク $index を復号できませんでした');
    }
    return wanted;
  }

  Future<Uint8List> _fetch(StreamSource source, int from, int to) async {
    Object? lastError;
    var url = source.upstreamUrl;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final res = await _client
            .get(
              Uri.parse(url),
              headers: {...source.headers, 'range': 'bytes=$from-$to'},
            )
            .timeout(const Duration(seconds: 30));
        if (res.statusCode != 206 && res.statusCode != 200) {
          throw HttpException('暗号文を取得できませんでした (${res.statusCode})');
        }
        final body = res.bodyBytes;
        final want = to - from + 1;
        if (body.length < want) {
          throw HttpException('暗号文が足りません (${body.length} / $want)');
        }
        return body.length == want
            ? body
            : Uint8List.sublistView(body, 0, want);
      } catch (err) {
        lastError = err;
        // 速い入り口につながらないときは、普通の入り口から取り直す
        url = api.videoDataFallback(url) ?? url;
        if (attempt == 2) break;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw HttpException('暗号文を取得できませんでした: $lastError');
  }
}

class _Range {
  const _Range(this.start, this.end) : satisfiable = true;
  const _Range.unsatisfiable() : start = 0, end = 0, satisfiable = false;

  final int start;
  final int end;
  final bool satisfiable;
}

library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';

import 'api.dart';
import 'kagi_http.dart';
import 'mp4_metadata.dart' show safeVideoName;
import 'crypto.dart' as c;
import 'storage.dart';
import 'cipher_store.dart';
import 'stream_server.dart';
import 'thumbnail.dart';
import 'video_sanitizer.dart';
import 'web_blob.dart';
import 'lock_guard.dart';

const int _webBatchChunks = 8;

const int _parallelRequests = 4;

const int _parallelUploads = 6;

// 通信が途切れても送り続けるまでの待ち時間。iPhone は Kagi を裏に回すと送信を止めるので、
// 長めに待ち、前面に戻ったときに続きから送れるようにする（サーバーも途中の送信を 24 時間残す）
const Duration _uploadPatience = Duration(hours: 6);
const int _bigVideoBytes = 512 * 1024 * 1024;
const int _bigChunkSize = 4 * 1024 * 1024;

const Duration _maxRetryWait = Duration(seconds: 8);
const int _keepLocalMaxBytes = 1024 * 1024 * 1024;

const String _videoCacheKey = 'videos';
const String _shareSecretsKey = 'share-secrets';

class PickedVideo {
  const PickedVideo({
    required this.path,
    required this.name,
    required this.size,
    this.mimeType = 'video/mp4',
    this.durationMs,
    this.file,
  });

  final String path;
  final String name;
  final int size;
  final String mimeType;
  final int? durationMs;

  final XFile? file;
}

class StoredVideo {
  const StoredVideo({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.totalSize,
    required this.chunkSize,
    required this.chunks,
    required this.nonce,
    required this.encryptedSize,
    required this.createdAt,
    required this.wrappedKey,
    required this.readable,
    this.durationMs,
    this.shareCount = 0,
    this.thumbnail,
    this.realSize,
  });

  final String id;
  final String name;
  final String mimeType;
  final int totalSize;
  final int chunkSize;
  final int chunks;
  final String nonce;
  final int encryptedSize;
  final int createdAt;
  final c.Sealed wrappedKey;

  final bool readable;
  final int? durationMs;
  final int shareCount;

  final Uint8List? thumbnail;

  /// 大きさを隠す詰め物を除いた、元の動画の大きさ（暗号化したメタ情報から。古い動画は無い）
  final int? realSize;

  /// 画面に出す大きさ
  int get shownSize => realSize ?? totalSize;

  StoredVideo withThumbnail(Uint8List image) => StoredVideo(
    id: id,
    name: name,
    mimeType: mimeType,
    totalSize: totalSize,
    chunkSize: chunkSize,
    chunks: chunks,
    nonce: nonce,
    encryptedSize: encryptedSize,
    createdAt: createdAt,
    wrappedKey: wrappedKey,
    readable: readable,
    durationMs: durationMs,
    shareCount: shareCount,
    thumbnail: image,
    realSize: realSize,
  );
}

class VideoList {
  const VideoList(this.items, this.offline);

  final List<StoredVideo> items;
  final bool offline;
}

class MediaProgress {
  const MediaProgress(this.phase, this.ratio, {this.done, this.total});

  final String phase;
  final double ratio;
  final int? done;
  final int? total;
}

class ShareLink {
  const ShareLink({
    required this.token,
    required this.url,
    required this.label,
    required this.views,
    required this.createdAt,
    this.videoId = '',
    this.videoIds = const [],
    this.expiresAt,
    this.maxViews,
    this.lastViewedAt,
  });

  final String token;

  final String? url;
  final String label;
  final int views;
  final int createdAt;
  final String videoId;

  final List<String> videoIds;
  final int? expiresAt;
  final int? maxViews;
  final int? lastViewedAt;
}

class Media {
  const Media._();

  static final _picker = ImagePicker();

  /// テストでだけ、動画のメタデータ除去を差し替える
  /// （Windows のテスト環境には Android の除去処理もブラウザも無いため）
  @visibleForTesting
  static Future<SanitizedVideo> Function(PickedVideo picked)? sanitizerForTest;

  static Future<void> _tick() => Future<void>.delayed(Duration.zero);

  static String _extensionOf(String name, String mime) {
    final match = RegExp(r'\.([A-Za-z0-9]{2,5})$').firstMatch(name);
    if (match != null) return '.${match.group(1)!.toLowerCase()}';
    if (mime.contains('quicktime')) return '.mov';
    if (mime.contains('webm')) return '.webm';
    return '.mp4';
  }

  static void _ensureNative() {
    if (kIsWeb) {
      throw ApiException(0, 'web_unsupported', 'ブラウザ版ではこの操作はできません。');
    }
  }

  static Future<PickedVideo?> pickVideo() async {
    final picked = await _picker.pickVideo(source: ImageSource.gallery);
    if (picked == null) return null;
    return _toPicked(picked);
  }

  static Future<List<PickedVideo>> pickVideos() async {
    if (kIsWeb) {
      // ブラウザ版は選んだ File をそのまま持つ（大きい動画でも全体をメモリに読まない）
      final files = await LockGuard.during(pickLocalVideos);
      return [
        for (final f in files)
          PickedVideo(
            path: f.url,
            name: _storedName(f.name),
            size: f.size,
            mimeType: f.mimeType,
            file: XFile(
              f.url,
              name: f.name,
              mimeType: f.mimeType,
              length: f.size,
            ),
          ),
      ];
    }
    final files = await LockGuard.during(_picker.pickMultiVideo);
    final out = <PickedVideo>[];
    for (final f in files) {
      try {
        out.add(await _toPicked(f));
      } catch (_) {}
    }
    return out;
  }

  // 保存するときの名前（MP4 にし、撮影日時が分かる名前は伏せる）。送っている間の一覧にも、この名前を出す
  static String _storedName(String name) {
    final safe = safeVideoName(name.isNotEmpty ? name : '動画.mp4');
    final base = safe.replaceFirst(RegExp(r'\.[^.]*$'), '');
    return '${base.isEmpty ? '動画' : base}.mp4';
  }

  static Future<PickedVideo> _toPicked(XFile picked) async {
    final size = kIsWeb
        ? await picked.length()
        : await File(picked.path).length();
    if (size <= 0) {
      throw ApiException(0, 'empty', '選んだ動画を読み取れませんでした。');
    }
    return PickedVideo(
      path: picked.path,
      name: _storedName(picked.name),
      size: size,
      mimeType: picked.mimeType ?? 'video/mp4',
      file: kIsWeb ? picked : null,
    );
  }

  static Future<VideoList> listVideos(List<int> dek) async {
    Map<String, dynamic>? payload;
    var offline = false;
    try {
      payload = await api.get(
        '/api/videos',
        timeout: const Duration(seconds: 20),
      );
      await KagiStorage.writeCache(_videoCacheKey, payload);
    } catch (err) {
      payload = await KagiStorage.readCache(_videoCacheKey);
      if (payload == null) rethrow;
      offline = true;
    }
    api.mediaBaseUrl = payload['mediaUrl'] as String?;

    final items = <StoredVideo>[];
    for (final raw in (payload['items'] as List? ?? const [])) {
      final v = (raw as Map).cast<String, dynamic>();
      Map<String, dynamic>? meta;
      try {
        meta = await c.openJson(
          dek,
          c.Sealed.fromJson((v['meta'] as Map).cast<String, dynamic>()),
        );
      } catch (_) {
        meta = null;
      }
      Uint8List? thumb;
      if (meta != null && v['thumb'] is Map) {
        try {
          thumb = await c.open(
            dek,
            c.Sealed.fromJson((v['thumb'] as Map).cast<String, dynamic>()),
          );
        } catch (_) {
          thumb = null;
        }
      }
      items.add(
        StoredVideo(
          id: v['id'] as String,
          name: meta == null ? '(復号できない動画)' : (meta['name'] as String? ?? '動画'),
          mimeType: meta == null
              ? 'video/mp4'
              : (meta['mime'] as String? ?? 'video/mp4'),
          durationMs: meta == null
              ? null
              : (meta['durationMs'] as num?)?.toInt(),
          totalSize: (v['totalSize'] as num).toInt(),
          chunkSize: (v['chunkSize'] as num).toInt(),
          chunks: (v['chunks'] as num).toInt(),
          nonce: v['nonce'] as String,
          encryptedSize: (v['encryptedSize'] as num?)?.toInt() ?? 0,
          createdAt: (v['createdAt'] as num?)?.toInt() ?? 0,
          wrappedKey: c.Sealed.fromJson(
            (v['wrappedKey'] as Map).cast<String, dynamic>(),
          ),
          readable: meta != null,
          shareCount: (v['shareCount'] as num?)?.toInt() ?? 0,
          thumbnail: thumb,
          realSize: meta == null ? null : (meta['size'] as num?)?.toInt(),
        ),
      );
    }
    return VideoList(items, offline);
  }

  static Future<T> _withRetry<T>(
    Future<T> Function() run, {
    int attempts = 3,
    bool Function()? shouldCancel,
  }) async {
    Object? lastError;
    for (var n = 0; n < attempts; n++) {
      if (shouldCancel?.call() == true) {
        throw ApiException(0, 'cancelled', '中止しました');
      }
      try {
        return await run();
      } catch (err) {
        lastError = err;
        final worth = err is ApiException ? err.worthRetrying : true;
        if (!worth || n == attempts - 1) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 800 * (n + 1)));
      }
    }
    throw lastError!;
  }

  static Future<T> _withPatience<T>(
    Future<T> Function() run, {
    bool Function()? shouldCancel,
    void Function(bool stalled)? onStall,
  }) async {
    final giveUpAt = DateTime.now().add(_uploadPatience);
    var wait = const Duration(seconds: 1);
    var stalled = false;
    while (true) {
      if (shouldCancel?.call() == true) {
        throw ApiException(0, 'cancelled', '中止しました');
      }
      try {
        final result = await run();
        if (stalled) onStall?.call(false);
        return result;
      } catch (err) {
        final worth = err is ApiException ? err.worthRetrying : true;
        if (!worth || DateTime.now().isAfter(giveUpAt)) rethrow;
        if (!stalled) {
          stalled = true;
          onStall?.call(true);
        }
        await Future<void>.delayed(wait);
        wait = wait * 2 > _maxRetryWait ? _maxRetryWait : wait * 2;
      }
    }
  }

  // ブラウザ版で動画の一部を読む。一時的に読めないことがあるので数回やり直し、
  // それでもだめなら（iPhone が一時ファイルを片付けたなど）選び直してもらう
  /// 先頭 8 バイトが ISO BMFF（MP4 / MOV）の ftyp ボックスか
  static bool _isIsoMedia(Uint8List head) =>
      head.length >= 8 &&
      head[4] == 0x66 && // f
      head[5] == 0x74 && // t
      head[6] == 0x79 && // y
      head[7] == 0x70; // p

  /// 大きさ [size]（16 バイト以上）の free ボックスの見出し。4GB 以上は 64 ビットの大きさで書く
  static Uint8List _freeBoxHeader(int size) {
    const four = 4294967296;
    final out = Uint8List(size < four ? 8 : 16);
    void put(int at, int v) {
      out[at] = (v ~/ 16777216) % 256;
      out[at + 1] = (v ~/ 65536) % 256;
      out[at + 2] = (v ~/ 256) % 256;
      out[at + 3] = v % 256;
    }

    put(0, size < four ? size : 1);
    out.setRange(4, 8, const [0x66, 0x72, 0x65, 0x65]); // free
    if (size >= four) {
      put(8, size ~/ four);
      put(12, size % four);
    }
    return out;
  }

  /// 詰め物（見出しのあとは 0）の [from]〜[to] の部分
  /// [index] 番目のチャンクの中身が、元の動画のどこからどこまでと、詰め物（free ボックス）の
  /// どこからどこまででできているか。詰め物は 1 チャンクより大きいことがある（大きな動画ほど
  /// 詰め物も大きい）ので、チャンクが丸ごと詰め物の中にあることもある
  @visibleForTesting
  static ({int readStart, int readEnd, int padFrom, int padTo}) chunkPlan(
    int index,
    int chunkSize,
    int totalSize,
    int realSize,
  ) {
    final start = index * chunkSize;
    final end = start + chunkSize < totalSize ? start + chunkSize : totalSize;
    final readEnd = end < realSize ? end : realSize;
    final readStart = start < readEnd ? start : readEnd;
    final padFrom = start > realSize ? start - realSize : 0;
    final padTo = end > realSize ? end - realSize : 0;
    return (
      readStart: readStart,
      readEnd: readEnd,
      padFrom: padTo > 0 ? padFrom : 0,
      padTo: padTo,
    );
  }

  static Uint8List _padSlice(Uint8List head, int from, int to) {
    final out = Uint8List(to - from);
    for (var i = from; i < to && i < head.length; i++) {
      out[i - from] = head[i];
    }
    return out;
  }

  /// サムネイルも大きさを段にそろえて封をする（サーバーの上限 256KB に掛からない範囲で）
  static Future<Map<String, String>> _sealThumb(
    List<int> dek,
    Uint8List image,
  ) async => (await c.seal(dek, c.padBytes(image, limit: 180 * 1024))).toJson();

  static Future<Uint8List> _readWebSlice(
    Object blob,
    int start,
    int end,
  ) async {
    Object? last;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return await readFileSlice(blob, start, end);
      } catch (err) {
        last = err;
        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }
    }
    throw ApiException(
      0,
      'read_failed',
      '動画を読み取れなくなりました（$last）。送り終わるまでアプリを閉じたり切り替えたりせず、もう一度選び直してください。',
    );
  }

  // 送った動画の、端末にある元のファイル（アプリを開いている間だけ覚える）
  static final Map<String, String> _localOriginals = {};

  /// 送った直後なら、端末にある元のファイルの場所（ブラウザ版は blob: の URL）
  static String? localOriginal(String videoId) {
    final path = _localOriginals[videoId];
    if (path == null) return null;
    if (!kIsWeb && !File(path).existsSync()) {
      _localOriginals.remove(videoId);
      return null;
    }
    return path;
  }

  /// 選んだ直後に作るサムネイル（送り終わるのを待たずに、送信中の欄と一覧へすぐ出す）
  static Future<Uint8List?> makePreview(PickedVideo picked) async {
    try {
      if (kIsWeb) {
        final file = picked.file;
        if (file == null) return null;
        return await makeVideoThumb(await openLocalFile(file.path));
      }
      return await nativeVideoFrame(picked.path);
    } catch (_) {
      return null;
    }
  }

  static Future<StoredVideo> uploadVideo({
    required List<int> dek,
    required PickedVideo picked,
    Future<Uint8List?>? preview,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
    void Function(bool stalled)? onStall,
  }) async {
    if (shouldCancel?.call() == true) {
      throw ApiException(0, 'cancelled', '中止しました');
    }
    final cleaned =
        await (sanitizerForTest?.call(picked) ??
            removeVideoMetadata(
              sourcePath: picked.path,
              name: picked.name,
              size: picked.size,
              mimeType: picked.mimeType,
              durationMs: picked.durationMs,
              sourceFile: picked.file,
            ));
    try {
      if (shouldCancel?.call() == true) {
        throw ApiException(0, 'cancelled', '中止しました');
      }
      final sanitized = PickedVideo(
        path: cleaned.path,
        name: cleaned.name,
        size: cleaned.size,
        mimeType: cleaned.mimeType,
        durationMs: cleaned.durationMs,
        file: cleaned.file,
      );
      final stored = await _uploadSanitizedVideo(
        dek: dek,
        picked: sanitized,
        preview: preview,
        onProgress: onProgress,
        shouldCancel: shouldCancel,
        onStall: onStall,
      );
      // 送った直後は、手元の元のファイルをそのまま再生する（サーバーから取り寄せて復号するのを待たない）
      _localOriginals[stored.id] = picked.path;
      return stored;
    } finally {
      await cleaned.cleanup?.call();
    }
  }

  static Future<StoredVideo> _uploadSanitizedVideo({
    required List<int> dek,
    required PickedVideo picked,
    Future<Uint8List?>? preview,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
    void Function(bool stalled)? onStall,
  }) async {
    final webFile = picked.file;
    if (kIsWeb && webFile == null) {
      throw ApiException(0, 'missing', '選んだ動画を読み取れませんでした。');
    }
    final File? source = kIsWeb ? null : File(picked.path);
    if (source != null && !source.existsSync()) {
      throw ApiException(0, 'missing', '選んだ動画を読み取れませんでした。');
    }
    final realSize = source?.lengthSync() ?? picked.size;
    final webBlob0 = source == null ? await openLocalFile(webFile!.path) : null;
    // MP4 / MOV なら、末尾に再生ソフトが読み飛ばす free ボックスを足して、大きさを段にそろえる。
    // サーバーや回線からは元の大きさが分からなくなる。読む側はふつうの MP4 として扱える
    Uint8List head;
    if (source != null) {
      final h = source.openSync(mode: FileMode.read);
      try {
        head = h.readSync(8);
      } finally {
        h.closeSync();
      }
    } else {
      head = await _readWebSlice(webBlob0!, 0, realSize < 8 ? realSize : 8);
    }
    final padSize = _isIsoMedia(head)
        ? c.paddedLength(realSize + 16, minimum: 0) - realSize
        : 0;
    final padHead = padSize > 0 ? _freeBoxHeader(padSize) : Uint8List(0);
    final totalSize = realSize + padSize;
    // 大きい動画は 4MB ずつ送る（1MB ずつだと 10GB で約 1 万回のやり取りになり、遅く不安定になる）
    final chunkSize = totalSize > _bigVideoBytes
        ? _bigChunkSize
        : c.defaultChunkSize;
    final fileKey = c.randomBytes(32);
    final fileNonce = c.makeFileNonce();

    final init = await _withPatience(
      () => api.post('/api/videos/init', {
        'chunkSize': chunkSize,
        'totalSize': totalSize,
        'nonce': c.toBase64(fileNonce),
      }, timeout: const Duration(seconds: 30)),
      shouldCancel: shouldCancel,
      onStall: onStall,
    );

    final videoId = init['videoId'] as String;
    final chunkCount = (init['chunks'] as num).toInt();
    if (init.containsKey('mediaUrl')) {
      api.mediaBaseUrl = init['mediaUrl'] as String?;
    }

    final screenLock = await keepScreenOn();
    // 送った暗号文を端末にも残しておく（次に見るときに速い）のは 1GB までの動画だけ。
    // 1〜2 時間の動画（数十 GB）まで残すと、端末の空きや iPhone の保存枠を使い切ってしまう
    final small = totalSize <= _keepLocalMaxBytes;
    final keepLocal = !small ? false : (kIsWeb ? await swPrepare() : true);
    if (!kIsWeb && keepLocal) CipherStore.touch(videoId);
    RandomAccessFile? handle;
    var cancelled = false;
    try {
      handle = source?.openSync(mode: FileMode.read);
      final Object? webBlob = webBlob0;
      // サムネイルは送るのと並べて作る（送り終わってから作ると、iPhone では間に合わないことがある）
      // 選んだ直後に作り始めた分があれば、それを使う
      final Future<Uint8List?>? webThumb =
          preview ??
          (webBlob == null
              ? null
              : makeVideoThumb(webBlob).catchError((Object _) => null));
      var sent = 0;
      var sentBytes = 0;

      await _runPool(chunkCount, _parallelUploads, (i) async {
        if (shouldCancel?.call() == true) {
          throw ApiException(0, 'cancelled', 'アップロードを中止しました');
        }
        final length = (chunkSize < totalSize - i * chunkSize)
            ? chunkSize
            : totalSize - i * chunkSize;
        final plan = chunkPlan(i, chunkSize, totalSize, realSize);
        final wantRead = plan.readEnd - plan.readStart;
        Uint8List plain;
        if (wantRead == 0) {
          plain = Uint8List(0);
        } else if (handle != null) {
          handle.setPositionSync(plan.readStart);
          plain = handle.readSync(wantRead);
        } else {
          plain = await _readWebSlice(webBlob!, plan.readStart, plan.readEnd);
        }
        // 元の動画の後ろは詰め物（チャンクが丸ごと詰め物のこともある）
        if (plan.padTo > 0 && plain.length == wantRead) {
          plain = c.concatBytes([
            plain,
            _padSlice(padHead, plan.padFrom, plan.padTo),
          ]);
        }
        if (plain.length != length) {
          throw ApiException(
            0,
            'read_failed',
            '動画を読み取れませんでした（チャンク $i: ${plain.length} / $length）',
          );
        }
        final cipher = await c.encryptChunk(fileKey, fileNonce, i, plain);
        await _withPatience(
          () => api.putChunkBytes(videoId, i, cipher),
          shouldCancel: shouldCancel,
          onStall: onStall,
        );
        if (keepLocal) {
          if (kIsWeb) {
            swStoreCipher(videoId, i, cipher);
          } else {
            CipherStore.write(videoId, i, cipher);
          }
        }
        sent += 1;
        sentBytes += length;
        onProgress?.call(
          MediaProgress(
            'upload',
            sent / chunkCount,
            done: sentBytes,
            total: totalSize,
          ),
        );
      });
      handle?.closeSync();
      handle = null;

      final meta = {
        'name': picked.name,
        'mime': picked.mimeType,
        'size': realSize,
        'durationMs': picked.durationMs,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      };
      final sealedMeta = (await c.sealJson(dek, meta)).toJson();
      final wrappedKey = (await c.seal(dek, fileKey)).toJson();
      Uint8List? thumb;
      if (webThumb != null) thumb = await webThumb;
      if (thumb == null && source != null) {
        thumb = await nativeVideoFrame(source.path);
      }
      final sealedThumb = thumb == null ? null : await _sealThumb(dek, thumb);

      final res = await _withPatience(
        () => api.post('/api/videos/$videoId/finish', {
          'meta': sealedMeta,
          'wrappedKey': wrappedKey,
          'thumb': ?sealedThumb,
        }, timeout: const Duration(seconds: 30)),
        shouldCancel: shouldCancel,
        onStall: onStall,
      );
      final item = (res['item'] as Map).cast<String, dynamic>();
      return _uploadedVideo(
        item,
        picked,
        totalSize,
        chunkSize,
        chunkCount,
        fileNonce,
        thumb,
        realSize,
      );
    } catch (err) {
      cancelled = err is ApiException && err.code == 'cancelled';
      try {
        await api.delete(
          '/api/videos/$videoId',
          timeout: const Duration(seconds: 10),
        );
      } catch (_) {}
      if (kIsWeb) {
        await swClearCache(videoId);
      } else {
        CipherStore.forget(videoId);
      }
      if (cancelled) throw ApiException(0, 'cancelled', 'アップロードを中止しました');
      rethrow;
    } finally {
      handle?.closeSync();
      await releaseScreen(screenLock);
    }
  }

  static StoredVideo _uploadedVideo(
    Map<String, dynamic> item,
    PickedVideo picked,
    int totalSize,
    int chunkSize,
    int chunkCount,
    Uint8List fileNonce,
    Uint8List? thumb,
    int realSize,
  ) {
    return StoredVideo(
      id: item['id'] as String,
      name: picked.name,
      mimeType: picked.mimeType,
      durationMs: picked.durationMs,
      totalSize: totalSize,
      chunkSize: chunkSize,
      chunks: chunkCount,
      nonce: c.toBase64(fileNonce),
      encryptedSize: (item['encryptedSize'] as num?)?.toInt() ?? 0,
      createdAt: (item['createdAt'] as num?)?.toInt() ?? 0,
      wrappedKey: c.Sealed.fromJson(
        (item['wrappedKey'] as Map).cast<String, dynamic>(),
      ),
      readable: true,
      thumbnail: thumb,
      realSize: realSize,
    );
  }

  static Future<Uint8List?> makeThumbnailFor(
    StoredVideo video,
    List<int> dek,
  ) async {
    if (!video.readable) return null;
    final fileKey = await c.open(dek, video.wrappedKey);
    if (kIsWeb) {
      final id = c.newId(16);
      final path = await startSwStream(
        id: id,
        dataUrl: api.videoDataUrl(video.id),
        fallbackUrl: api.videoDataBaseUrl(video.id),
        headers: api.authHeaders(),
        keyRaw: fileKey,
        nonce: c.fromBase64(video.nonce),
        totalSize: video.totalSize,
        chunkSize: video.chunkSize,
        chunks: video.chunks,
        mimeType: video.mimeType,
        cacheKey: video.id,
      );
      if (path == null) return null;
      try {
        return await makeVideoThumbFromUrl('${Uri.base.origin}$path');
      } finally {
        await stopSwStream(id);
      }
    }
    final handle = await startStream(video: video, dek: dek);
    try {
      return await nativeVideoFrame(handle.url);
    } finally {
      await stopStream(handle);
    }
  }

  static Future<void> saveThumbnail(
    List<int> dek,
    StoredVideo video,
    Uint8List jpeg,
  ) async {
    final sealed = await _sealThumb(dek, jpeg);
    await api.put('/api/videos/${video.id}/thumb', {
      'thumb': sealed,
    }, timeout: const Duration(seconds: 20));
  }

  static Future<Map<String, dynamic>> clearPendingUploads() =>
      api.delete('/api/videos/pending', timeout: const Duration(seconds: 20));

  static Future<void> removeVideo(StoredVideo video) async {
    _localOriginals.remove(video.id);
    await api.delete(
      '/api/videos/${video.id}',
      timeout: const Duration(seconds: 20),
    );
    if (kIsWeb) {
      await swClearCache(video.id);
      return;
    }
    CipherStore.forget(video.id);
    final dir = KagiStorage.mediaDirectory();
    if (dir == null) return;
    final file = File(
      '${dir.path}${Platform.pathSeparator}${video.id}${_extensionOf(video.name, video.mimeType)}',
    );
    if (file.existsSync()) file.deleteSync();
  }

  static Future<StreamHandle> startStream({
    required StoredVideo video,
    required List<int> dek,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
    bool downloadAll = false,
  }) async {
    if (!video.readable) {
      throw ApiException(0, 'unreadable', 'この動画の鍵を開けませんでした。');
    }

    final fileKey = await c.open(dek, video.wrappedKey);
    if (kIsWeb) {
      if (!downloadAll) {
        final id = c.newId(16);
        final path = await startSwStream(
          id: id,
          dataUrl: api.videoDataUrl(video.id),
          fallbackUrl: api.videoDataBaseUrl(video.id),
          headers: api.authHeaders(),
          keyRaw: fileKey,
          nonce: c.fromBase64(video.nonce),
          totalSize: video.totalSize,
          chunkSize: video.chunkSize,
          chunks: video.chunks,
          mimeType: video.mimeType,
          cacheKey: video.id,
        );
        if (path != null) {
          return StreamHandle(id: id, url: '${Uri.base.origin}$path');
        }
      }
      return _startWebPlayback(video, fileKey, onProgress, shouldCancel);
    }
    final server = await MediaStreamServer.instance();
    CipherStore.touch(video.id);

    final id = c.newId(16);
    final url = server.publish(
      StreamSource(
        id: id,
        upstreamUrl: api.videoDataUrl(video.id),
        headers: api.authHeaders(),
        fileKey: fileKey,
        fileNonce: c.fromBase64(video.nonce),
        totalSize: video.totalSize,
        chunkSize: video.chunkSize,
        chunks: video.chunks,
        mimeType: video.mimeType,
        cacheKey: video.id,
      ),
    );
    return StreamHandle(id: id, url: url);
  }

  static Future<double> cachedRatio(StoredVideo video) async {
    if (video.chunks == 0) return 0;
    final n = kIsWeb
        ? await swCachedChunks(video.id, video.chunks)
        : CipherStore.count(video.id, video.chunks);
    return n / video.chunks;
  }

  static Future<void> keepOnDevice({
    required StoredVideo video,
    StreamHandle? handle,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
  }) async {
    if (kIsWeb) {
      if (handle == null || !await swPrefetchAll(handle.id)) {
        throw ApiException(0, 'unsupported', 'この端末では取っておけません。');
      }
      while (true) {
        if (shouldCancel?.call() == true) return;
        final ratio = await cachedRatio(video);
        onProgress?.call(MediaProgress('download', ratio));
        if (ratio >= 1) return;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }

    CipherStore.touch(video.id);
    final url = api.videoDataUrl(video.id);
    final batches = (video.chunks + _webBatchChunks - 1) ~/ _webBatchChunks;
    var done = CipherStore.count(video.id, video.chunks);
    onProgress?.call(MediaProgress('download', done / video.chunks));
    await _runPool(batches, _parallelRequests, (b) async {
      if (shouldCancel?.call() == true) {
        throw ApiException(0, 'cancelled', '中止しました');
      }
      final from = b * _webBatchChunks;
      final to = (from + _webBatchChunks < video.chunks)
          ? from + _webBatchChunks - 1
          : video.chunks - 1;
      var missing = false;
      for (var i = from; i <= to; i++) {
        if (CipherStore.read(video.id, i) == null) {
          missing = true;
          break;
        }
      }
      if (!missing) return;
      final first = c.chunkRange(from, video.chunkSize, video.totalSize);
      final last = c.chunkRange(to, video.chunkSize, video.totalSize);
      final batch = await _withRetry(
        () => api.fetchRange(url, first.start, last.start + last.length - 1),
        shouldCancel: shouldCancel,
      );
      var offset = 0;
      for (var i = from; i <= to; i++) {
        final range = c.chunkRange(i, video.chunkSize, video.totalSize);
        if (offset + range.length > batch.length) break;
        CipherStore.write(
          video.id,
          i,
          Uint8List.fromList(batch.sublist(offset, offset + range.length)),
        );
        offset += range.length;
        done += 1;
      }
      onProgress?.call(MediaProgress('download', done / video.chunks));
    });
  }

  static Future<void> clearDeviceCache() async {
    if (kIsWeb) {
      await swClearCache();
    } else {
      KagiStorage.clearCipher();
    }
  }

  static Future<void> stopStream(StreamHandle? handle) async {
    if (handle == null) return;
    if (kIsWeb) {
      if (handle.url.startsWith('blob:')) {
        revokeBlobUrl(handle.url);
      } else {
        await stopSwStream(handle.id);
      }
      return;
    }
    final server = await MediaStreamServer.instance();
    server.unpublish(handle.id);
  }

  static Future<StreamHandle> _startWebPlayback(
    StoredVideo video,
    Uint8List fileKey,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
  ) async {
    final url = api.videoDataUrl(video.id);
    final nonce = c.fromBase64(video.nonce);
    final parts = List<Uint8List?>.filled(video.chunks, null);
    final batches = (video.chunks + _webBatchChunks - 1) ~/ _webBatchChunks;
    var doneChunks = 0;
    onProgress?.call(const MediaProgress('download', 0));

    await _runPool(batches, _parallelRequests, (b) async {
      if (shouldCancel?.call() == true) {
        throw ApiException(0, 'cancelled', '中止しました');
      }
      final from = b * _webBatchChunks;
      final to = (from + _webBatchChunks < video.chunks)
          ? from + _webBatchChunks
          : video.chunks;
      final first = c.chunkRange(from, video.chunkSize, video.totalSize);
      final last = c.chunkRange(to - 1, video.chunkSize, video.totalSize);
      final batch = await _withRetry(
        () => api.fetchRange(url, first.start, last.start + last.length - 1),
        shouldCancel: shouldCancel,
      );

      var offset = 0;
      for (var i = from; i < to; i++) {
        final range = c.chunkRange(i, video.chunkSize, video.totalSize);
        if (offset + range.length > batch.length) {
          throw ApiException(0, 'short_chunk', '暗号文が足りません（チャンク $i）');
        }
        final cipher = Uint8List.sublistView(
          batch,
          offset,
          offset + range.length,
        );
        parts[i] = await c.decryptChunk(fileKey, nonce, i, cipher);
        offset += range.length;
      }
      doneChunks += to - from;
      onProgress?.call(
        MediaProgress(
          'decrypt',
          doneChunks / video.chunks,
          done: doneChunks * video.chunkSize > video.totalSize
              ? video.totalSize
              : doneChunks * video.chunkSize,
          total: video.totalSize,
        ),
      );
    });

    return StreamHandle(
      id: c.newId(16),
      url: createBlobUrl(parts.cast<Uint8List>(), video.mimeType),
    );
  }

  static Future<void> _runPool(
    int count,
    int concurrency,
    Future<void> Function(int index) task,
  ) async {
    var next = 0;
    Object? failure;
    StackTrace? failureStack;
    Future<void> worker() async {
      while (failure == null && next < count) {
        final index = next++;
        try {
          await task(index);
        } catch (err, st) {
          failure ??= err;
          failureStack ??= st;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < (concurrency < count ? concurrency : count); i++)
        worker(),
    ]);
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
  }

  static Future<String> prepareForPlayback({
    required StoredVideo video,
    required List<int> dek,
    void Function(MediaProgress)? onProgress,
    bool Function()? shouldCancel,
  }) async {
    _ensureNative();

    final dir = KagiStorage.mediaDirectory();
    if (dir == null) {
      throw ApiException(0, 'no_dir', '保存先を用意できませんでした。');
    }
    final sep = Platform.pathSeparator;
    final outFile = File(
      '${dir.path}$sep${video.id}${_extensionOf(video.name, video.mimeType)}',
    );
    if (outFile.existsSync() && outFile.lengthSync() == video.totalSize) {
      return outFile.path;
    }

    final encFile = File('${dir.path}$sep${video.id}.enc');
    if (encFile.existsSync()) encFile.deleteSync();

    onProgress?.call(const MediaProgress('download', 0));
    await _downloadTo(api.videoDataUrl(video.id), encFile, (received, total) {
      final expected = total > 0 ? total : video.encryptedSize;
      onProgress?.call(
        MediaProgress(
          'download',
          expected > 0 ? (received / expected).clamp(0.0, 1.0) : 0,
        ),
      );
    });

    if (!encFile.existsSync() || encFile.lengthSync() < video.totalSize) {
      throw ApiException(0, 'incomplete', '暗号文のダウンロードが完了しませんでした。');
    }

    final fileKey = await c.open(dek, video.wrappedKey);
    final fileNonce = c.fromBase64(video.nonce);

    if (outFile.existsSync()) outFile.deleteSync();
    outFile.createSync(recursive: true);

    final read = encFile.openSync(mode: FileMode.read);
    final write = outFile.openSync(mode: FileMode.write);
    try {
      var written = 0;
      for (var i = 0; i < video.chunks; i++) {
        if (shouldCancel?.call() == true) {
          throw ApiException(0, 'cancelled', '中止しました');
        }
        final range = c.chunkRange(i, video.chunkSize, video.totalSize);
        read.setPositionSync(range.start);
        final cipher = read.readSync(range.length);
        if (cipher.length != range.length) {
          throw ApiException(
            0,
            'short_chunk',
            '暗号文が足りません（チャンク $i: ${cipher.length} / ${range.length}）',
          );
        }
        final plain = await c.decryptChunk(fileKey, fileNonce, i, cipher);
        write.setPositionSync(written);
        write.writeFromSync(plain);
        written += plain.length;
        onProgress?.call(MediaProgress('decrypt', (i + 1) / video.chunks));
        await _tick();
      }
      if (written != video.totalSize) {
        throw ApiException(
          0,
          'size_mismatch',
          '復号後のサイズが合いません（$written / ${video.totalSize}）',
        );
      }
    } catch (_) {
      read.closeSync();
      write.closeSync();
      if (outFile.existsSync()) outFile.deleteSync();
      if (encFile.existsSync()) encFile.deleteSync();
      rethrow;
    }
    read.closeSync();
    write.closeSync();
    if (encFile.existsSync()) encFile.deleteSync();

    return outFile.path;
  }

  static Future<void> _downloadTo(
    String url,
    File target,
    void Function(int received, int total) onProgress,
  ) async {
    final client = createKagiHttpClient();
    try {
      final request = http.Request('GET', Uri.parse(url))
        ..headers.addAll(api.authHeaders());
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw ApiException(
          response.statusCode,
          'download_failed',
          '暗号文を取得できませんでした (${response.statusCode})',
        );
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = target.openWrite();
      await response.stream
          .map((chunk) {
            received += chunk.length;
            onProgress(received, total);
            return chunk;
          })
          .pipe(sink);
    } finally {
      client.close();
    }
  }

  static Future<Map<String, String>> _loadSecrets(List<int> dek) async {
    final sealed = await KagiStorage.readCache(_shareSecretsKey);
    if (sealed == null) return {};
    try {
      final plain = await c.openJson(dek, c.Sealed.fromJson(sealed));
      return plain.map((k, v) => MapEntry(k, v as String));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveSecrets(
    List<int> dek,
    Map<String, String> store,
  ) async {
    await KagiStorage.writeCache(
      _shareSecretsKey,
      (await c.sealJson(dek, store)).toJson(),
    );
  }

  static Future<ShareLink> createShare({
    required List<int> dek,
    required StoredVideo video,
    required String password,
    int? expiresInHours,
    int? maxViews,
    String label = '',
  }) => createShareMany(
    dek: dek,
    videos: [video],
    password: password,
    expiresInHours: expiresInHours,
    maxViews: maxViews,
    label: label,
  );

  static Future<ShareLink> createShareMany({
    required List<int> dek,
    required List<StoredVideo> videos,
    required String password,
    int? expiresInHours,
    int? maxViews,
    String label = '',
  }) async {
    if (password.length < 4) {
      throw ApiException(0, 'weak', '共有パスワードは 4 文字以上にしてください。');
    }
    if (videos.isEmpty) {
      throw ApiException(0, 'no_items', '共有する動画を選んでください。');
    }
    final secret = c.toBase64Url(c.randomBytes(16));
    final salt = c.randomBytes(16);
    final shareKey = await c.deriveShareKey(password, secret, salt);

    final items = <Map<String, dynamic>>[];
    for (final video in videos) {
      final fileKey = await c.open(dek, video.wrappedKey);
      items.add({
        'videoId': video.id,
        'wrappedKey': (await c.seal(shareKey, fileKey)).toJson(),
        'nameCt': (await c.sealJson(shareKey, {
          'name': video.name,
          'mime': video.mimeType,
          'createdAt': video.createdAt,
        })).toJson(),
      });
    }
    final common = {
      'kdf': {'salt': c.toBase64(salt), 'iterations': c.shareIterations},
      'expiresInHours': ?expiresInHours,
      'maxViews': ?maxViews,
      'labelCt': ?(label.trim().isEmpty
          ? null
          : (await c.sealJson(dek, {'label': label.trim()})).toJson()),
      // リンクの「#」以降の秘密を、自分の鍵で暗号化してサーバーにも預ける（サーバーには読めない）。
      // 端末の保存データが消えても、ほかの端末からでもリンクを出し直せるようにする
      'secretCt': (await c.sealJson(dek, {'secret': secret})).toJson(),
    };
    final res = videos.length == 1
        ? await api.post('/api/videos/${videos.first.id}/share', {
            'wrappedKey': items.first['wrappedKey'],
            'nameCt': items.first['nameCt'],
            ...common,
          }, timeout: const Duration(seconds: 30))
        : await api.post('/api/shares', {
            'items': items,
            ...common,
          }, timeout: const Duration(seconds: 60));

    final share = (res['share'] as Map).cast<String, dynamic>();
    final token = share['token'] as String;

    final store = await _loadSecrets(dek);
    store[token] = secret;
    await _saveSecrets(dek, store);

    return ShareLink(
      token: token,
      url: '${res['urlBase']}#$secret',
      label: label,
      views: 0,
      createdAt: (share['createdAt'] as num?)?.toInt() ?? 0,
      videoId: videos.first.id,
      videoIds: [for (final v in videos) v.id],
      expiresAt: (share['expiresAt'] as num?)?.toInt(),
      maxViews: (share['maxViews'] as num?)?.toInt(),
    );
  }

  static Future<List<ShareLink>> listShares(List<int> dek) async {
    final res = await api.get(
      '/api/shares',
      timeout: const Duration(seconds: 20),
    );
    final secrets = await _loadSecrets(dek);
    final out = <ShareLink>[];
    for (final raw in (res['items'] as List? ?? const [])) {
      final s = (raw as Map).cast<String, dynamic>();
      final token = s['token'] as String;
      var secret = secrets[token];
      final secretCt = s['secretCt'];
      if (secret == null && secretCt is Map) {
        try {
          final m = await c.openJson(
            dek,
            c.Sealed.fromJson(secretCt.cast<String, dynamic>()),
          );
          secret = m['secret'] as String?;
          if (secret != null) secrets[token] = secret;
        } catch (_) {}
      } else if (secret != null && secretCt == null) {
        // 前の版で作ったリンク：この端末に残っている秘密を、暗号化してサーバーにも預けておく
        try {
          await api.put('/api/shares/$token/secret', {
            'secretCt': (await c.sealJson(dek, {'secret': secret})).toJson(),
          }, timeout: const Duration(seconds: 20));
        } catch (_) {}
      }
      var label = '';
      if (s['labelCt'] is Map) {
        try {
          final m = await c.openJson(
            dek,
            c.Sealed.fromJson((s['labelCt'] as Map).cast<String, dynamic>()),
          );
          label = (m['label'] as String?) ?? '';
        } catch (_) {
          label = '';
        }
      }
      out.add(
        ShareLink(
          token: token,
          url: secret == null ? null : '${s['urlBase']}#$secret',
          label: label,
          views: (s['views'] as num?)?.toInt() ?? 0,
          createdAt: (s['createdAt'] as num?)?.toInt() ?? 0,
          videoId: (s['videoId'] as String?) ?? '',
          videoIds: [
            for (final id in (s['videoIds'] as List? ?? [s['videoId']]))
              if (id is String) id,
          ],
          expiresAt: (s['expiresAt'] as num?)?.toInt(),
          maxViews: (s['maxViews'] as num?)?.toInt(),
          lastViewedAt: (s['lastViewedAt'] as num?)?.toInt(),
        ),
      );
    }
    await _saveSecrets(dek, secrets);
    return out;
  }

  static Future<void> revokeShare(List<int> dek, String token) async {
    await api.delete(
      '/api/shares/$token',
      timeout: const Duration(seconds: 20),
    );
    final store = await _loadSecrets(dek);
    if (store.remove(token) != null) await _saveSecrets(dek, store);
  }

  static Future<Map<String, dynamic>> usage() =>
      api.get('/api/usage', timeout: const Duration(seconds: 20));
}

class StreamHandle {
  const StreamHandle({required this.id, required this.url});

  final String id;

  final String url;
}

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

final Map<String, JSObject> _streams = {};
bool _listening = false;

Future<web.ServiceWorker?> _ensureWorker() async {
  try {
    if (!web.window.isSecureContext) return null;
    if (!(web.window.navigator as JSObject).has('serviceWorker')) return null;
    final container = web.window.navigator.serviceWorker;
    await container
        .register('/share-sw.js'.toJS, web.RegistrationOptions(scope: '/'))
        .toDart;
    await container.ready.toDart;
    if (container.controller == null) {
      final taken = Completer<void>();
      void onChange(web.Event _) {
        if (!taken.isCompleted) taken.complete();
      }

      final listener = onChange.toJS;
      container.addEventListener('controllerchange', listener);
      await taken.future.timeout(const Duration(seconds: 5), onTimeout: () {});
      container.removeEventListener('controllerchange', listener);
    }
    final worker = container.controller;
    if (worker != null) _listenForQuestions(container);
    return worker;
  } catch (_) {
    return null;
  }
}

Future<bool> swPrepare() async => await _ensureWorker() != null;

void swStoreCipher(String cacheKey, int index, Uint8List cipher) {
  try {
    final worker = web.window.navigator.serviceWorker.controller;
    if (worker == null) return;
    worker.postMessage(
      JSObject()
        ..['type'] = 'storeCipher'.toJS
        ..['key'] = cacheKey.toJS
        ..['index'] = index.toJS
        ..['bytes'] = cipher.toJS,
    );
  } catch (_) {}
}

Future<String?> startSwStream({
  required String id,
  required String dataUrl,
  String? fallbackUrl,
  required Map<String, String> headers,
  required Uint8List keyRaw,
  required Uint8List nonce,
  required int totalSize,
  required int chunkSize,
  required int chunks,
  required String mimeType,
  String? cacheKey,
}) async {
  try {
    final worker = await _ensureWorker();
    if (worker == null) return null;

    final jsHeaders = JSObject();
    headers.forEach((k, v) => jsHeaders[k] = v.toJS);
    final source = JSObject()
      ..['id'] = id.toJS
      ..['dataUrl'] = dataUrl.toJS
      ..['fallbackUrl'] = fallbackUrl?.toJS
      ..['headers'] = jsHeaders
      ..['keyRaw'] = keyRaw.toJS
      ..['nonce'] = nonce.toJS
      ..['totalSize'] = totalSize.toJS
      ..['chunkSize'] = chunkSize.toJS
      ..['chunks'] = chunks.toJS
      ..['mime'] = mimeType.toJS
      ..['cacheKey'] = cacheKey?.toJS;

    final reply = await _ask(
      worker,
      JSObject()
        ..['type'] = 'publish'.toJS
        ..['source'] = source,
    );
    if (reply == null || reply['ok'] != true.toJS) return null;
    _streams[id] = source;
    return '/stream/$id';
  } catch (_) {
    return null;
  }
}

Future<void> stopSwStream(String id) async {
  final had = _streams.remove(id) != null;
  if (!had) return;
  try {
    final worker = web.window.navigator.serviceWorker.controller;
    if (worker != null) {
      await _ask(
        worker,
        JSObject()
          ..['type'] = 'unpublish'.toJS
          ..['id'] = id.toJS,
      );
    }
  } catch (_) {}
}

Future<web.ServiceWorker?> _worker() async {
  try {
    if (!(web.window.navigator as JSObject).has('serviceWorker')) return null;
    final container = web.window.navigator.serviceWorker;
    final active = container.controller;
    if (active != null) return active;
    final reg = await container.getRegistration('/').toDart;
    return reg?.active;
  } catch (_) {
    return null;
  }
}

Future<int> swCachedChunks(String cacheKey, int chunks) async {
  final worker = await _worker();
  if (worker == null) return 0;
  final reply = await _ask(
    worker,
    JSObject()
      ..['type'] = 'cacheStatus'.toJS
      ..['key'] = cacheKey.toJS
      ..['chunks'] = chunks.toJS,
  );
  return (reply?['count'] as JSNumber?)?.toDartInt ?? 0;
}

Future<bool> swPrefetchAll(String id) async {
  final worker = await _worker();
  if (worker == null) return false;
  final reply = await _ask(
    worker,
    JSObject()
      ..['type'] = 'prefetchAll'.toJS
      ..['id'] = id.toJS,
  );
  return reply?['ok'] == true.toJS;
}

Future<void> swClearCache([String? cacheKey]) async {
  final worker = await _worker();
  if (worker == null) return;
  await _ask(
    worker,
    JSObject()
      ..['type'] = 'clearCache'.toJS
      ..['key'] = cacheKey?.toJS,
  );
}

Future<void> stopAllSwStreams() async {
  for (final id in _streams.keys.toList()) {
    await stopSwStream(id);
  }
}

Future<JSObject?> _ask(web.ServiceWorker worker, JSObject message) {
  final done = Completer<JSObject?>();
  final channel = web.MessageChannel();
  channel.port1.onmessage = ((web.MessageEvent e) {
    if (!done.isCompleted) done.complete(e.data as JSObject?);
  }).toJS;
  worker.postMessage(message, [channel.port2].toJS);
  return done.future.timeout(const Duration(seconds: 5), onTimeout: () => null);
}

void _listenForQuestions(web.ServiceWorkerContainer container) {
  if (_listening) return;
  _listening = true;
  container.addEventListener(
    'message',
    ((web.MessageEvent e) {
      final data = e.data;
      if (data == null || !data.isA<JSObject>()) return;
      final msg = data as JSObject;
      if (msg['type'] != 'need'.toJS) return;
      final ports = e.ports.toDart;
      if (ports.isEmpty) return;
      final id = (msg['id'] as JSString?)?.toDart;
      final source = id == null ? null : _streams[id];
      ports.first.postMessage(JSObject()..['source'] = source);
    }).toJS,
  );
}

String createBlobUrl(List<Uint8List> parts, String mimeType) {
  final jsParts = <JSAny>[for (final p in parts) p.toJS].toJS;
  final blob = web.Blob(jsParts, web.BlobPropertyBag(type: mimeType));
  return web.URL.createObjectURL(blob);
}

void revokeBlobUrl(String url) => web.URL.revokeObjectURL(url);

// 選んだ動画（File）と、それから作った Blob を URL ごとに持っておく。
// iPhone の Safari は blob: の URL を fetch すると中身を全部メモリに読み込むので、1GB 近い動画だと
// 「TypeError: Load failed」で止まる。File / Blob をそのまま slice すれば、必要な部分だけを読む
final Map<String, web.Blob> _localBlobs = {};

// 選ぶのに使った input も持っておく。iPhone は input が片付けられると、写真ライブラリから
// 一時的に写した動画のファイルを消すことがあり、あとで読むと「NotFoundError」になる
final List<web.HTMLInputElement> _pickers = [];

String rememberLocalBlob(Object blob) {
  final url = web.URL.createObjectURL(blob as web.Blob);
  _localBlobs[url] = blob;
  return url;
}

void forgetLocalBlob(String url) {
  if (_localBlobs.remove(url) != null) web.URL.revokeObjectURL(url);
}

class LocalPickedFile {
  const LocalPickedFile(this.url, this.name, this.size, this.mimeType);
  final String url;
  final String name;
  final int size;
  final String mimeType;
}

/// ファイルを選ぶ画面を出し、選んだ動画を返す（File は手元に持ったまま、URL で受け渡す）
Future<List<LocalPickedFile>> pickLocalVideos() {
  final done = Completer<List<LocalPickedFile>>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = 'video/*'
    ..multiple = true;
  input.style.cssText =
      'position:fixed;left:-9999px;top:0;width:1px;height:1px;opacity:0;';
  web.document.body?.append(input);
  _pickers.add(input);
  // 古い input は 30 個まで残す（それより前に選んだ動画は送り終わっているはず）
  while (_pickers.length > 30) {
    _pickers.removeAt(0).remove();
  }

  void finish() {
    if (done.isCompleted) return;
    final files = input.files;
    final out = <LocalPickedFile>[];
    if (files != null) {
      for (var i = 0; i < files.length; i++) {
        final f = files.item(i);
        if (f == null || f.size <= 0) continue;
        out.add(
          LocalPickedFile(
            rememberLocalBlob(f),
            f.name.isNotEmpty ? f.name : '動画.mp4',
            f.size,
            f.type.isNotEmpty ? f.type : 'video/mp4',
          ),
        );
      }
    }
    done.complete(out);
  }

  input.addEventListener('change', ((web.Event _) => finish()).toJS);
  input.addEventListener('cancel', ((web.Event _) => finish()).toJS);
  // cancel が来ないブラウザ向け：画面に戻ってきて少し待っても何も選ばれていなければ、やめたとみなす
  late final JSFunction onFocus;
  onFocus = ((web.Event _) {
    web.window.removeEventListener('focus', onFocus);
    Timer(const Duration(seconds: 2), () {
      if ((input.files?.length ?? 0) == 0) finish();
    });
  }).toJS;
  web.window.addEventListener('focus', onFocus);
  input.click();
  return done.future;
}

Future<Object> openLocalFile(String url) async {
  final known = _localBlobs[url];
  if (known != null) return known;
  final response = await web.window.fetch(url.toJS).toDart;
  return await response.blob().toDart;
}

Future<Uint8List> readFileSlice(Object file, int start, int end) async {
  final slice = (file as web.Blob).slice(start, end);
  final buffer = await slice.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

Future<Object?> keepScreenOn() async {
  try {
    return await web.window.navigator.wakeLock.request('screen').toDart;
  } catch (_) {
    return null;
  }
}

Future<void> releaseScreen(Object? lock) async {
  if (lock == null) return;
  try {
    await (lock as web.WakeLockSentinel).release().toDart;
  } catch (_) {}
}

const int _thumbSize = 320;

Future<bool> _once(web.EventTarget target, String type, Duration timeout) {
  final done = Completer<bool>();
  late final JSFunction listener;
  listener = ((web.Event _) {
    if (!done.isCompleted) done.complete(true);
  }).toJS;
  target.addEventListener(type, listener);
  return done.future
      .timeout(timeout, onTimeout: () => false)
      .whenComplete(() => target.removeEventListener(type, listener));
}

Future<Uint8List?> _drawToJpeg(web.HTMLVideoElement video) async {
  final w = video.videoWidth;
  final h = video.videoHeight;
  if (w == 0 || h == 0) return null;
  final scale = _thumbSize / (w > h ? w : h);
  final cw = (w * (scale < 1 ? scale : 1)).round();
  final ch = (h * (scale < 1 ? scale : 1)).round();
  final canvas = web.HTMLCanvasElement()
    ..width = cw
    ..height = ch;
  final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
  if (ctx == null) return null;
  ctx.drawImage(video, 0, 0, cw, ch);
  final done = Completer<web.Blob?>();
  canvas.toBlob(
    ((web.Blob? b) {
      if (!done.isCompleted) done.complete(b);
    }).toJS,
    'image/jpeg',
    0.72.toJS,
  );
  final blob = await done.future.timeout(
    const Duration(seconds: 5),
    onTimeout: () => null,
  );
  if (blob == null) return null;
  final buffer = await blob.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

Future<Uint8List?> makeVideoThumb(Object file) async {
  final url = web.URL.createObjectURL(file as web.Blob);
  try {
    // 大きい動画だと iPhone は読み込みに 10 秒以上かかることがある
    return await _thumbFromUrl(url, const Duration(seconds: 30));
  } finally {
    web.URL.revokeObjectURL(url);
  }
}

Future<Uint8List?> makeVideoThumbFromUrl(String url) =>
    _thumbFromUrl(url, const Duration(seconds: 40));

Future<Uint8List?> _thumbFromUrl(String url, Duration wait) async {
  final video = web.HTMLVideoElement()
    ..muted = true
    ..playsInline = true
    ..preload = 'auto';
  video.setAttribute('muted', '');
  video.setAttribute('playsinline', '');
  final loaded = _once(video, 'loadeddata', wait);
  video.src = url;
  try {
    video.play().toDart.catchError((Object _) => null);
    if (!await loaded) return null;
    video.pause();
    final duration = video.duration;
    final at = duration.isFinite && duration > 0
        ? (duration < 3 ? duration / 3 : 1.0)
        : 0.0;
    if (at > 0) {
      final seeked = _once(video, 'seeked', wait);
      video.currentTime = at;
      await seeked;
    }
    return await _drawToJpeg(video);
  } catch (_) {
    return null;
  } finally {
    video.pause();
    video.removeAttribute('src');
    video.load();
  }
}

Future<Uint8List?> captureVideoFrame() async {
  try {
    final video = _findVideo(web.document);
    if (video == null) return null;
    return await _drawToJpeg(video);
  } catch (_) {
    return null;
  }
}

web.HTMLVideoElement? _findVideo(web.Node root) {
  final r = root as JSObject;
  final found = r.callMethod<web.Element?>('querySelector'.toJS, 'video'.toJS);
  if (found != null) return found as web.HTMLVideoElement;
  final all = r.callMethod<web.NodeList>('querySelectorAll'.toJS, '*'.toJS);
  for (var i = 0; i < all.length; i++) {
    final el = all.item(i) as web.Element?;
    final shadow = el?.shadowRoot;
    if (shadow != null) {
      final inner = _findVideo(shadow);
      if (inner != null) return inner;
    }
  }
  return null;
}

/// 送信中かどうかをページに知らせる（送信中は新しい版への自動の切り替えを待つ）
void setPageBusy(bool busy) {
  try {
    (web.window as JSObject)['__kagiBusy'] = busy.toJS;
  } catch (_) {}
}

/// 設定画面の「更新を確認」。index.html の __kagiCheckUpdate を呼ぶ（無ければ読み込み直す）
Future<String> checkWebUpdate() async {
  try {
    final win = web.window as JSObject;
    if (!win.has('__kagiCheckUpdate')) {
      web.window.location.reload();
      return 'updating';
    }
    final result = await (win.callMethod<JSPromise<JSString>>(
      '__kagiCheckUpdate'.toJS,
    )).toDart;
    return result.toDart;
  } catch (_) {
    return 'error';
  }
}

/// 今動いている版の番号（index.html が起動したときに覚えた値。分からなければ 0）
int webAppVersion() {
  try {
    final v = (web.window as JSObject)['__kagiVersion'];
    return v.isA<JSNumber>() ? (v as JSNumber).toDartInt : 0;
  } catch (_) {
    return 0;
  }
}

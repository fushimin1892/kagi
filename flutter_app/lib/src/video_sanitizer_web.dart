import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart' show XFile;
import 'package:web/web.dart' as web;

import 'api.dart';
import 'mp4_metadata.dart';
import 'sanitized_video.dart';
import 'web_blob_web.dart';

// どの動画も MP4 にして保存する（iPhone・Android・PC で同じように再生できるように）。
// MP4 / MOV は録画し直さずに、入れ物の中のメタデータの箱だけを消し、MOV は MP4 の印（ftyp）に付け替える
// （mp4_metadata.dart）。動画の本体は読み込まず、元のファイルの一部（slice）と書き換えた箱をつなぐ。
// WebM など MP4 / MOV でないものは、ブラウザで再生しながら MP4 に録画し直す（PC の Chrome / Edge など）。
// iPhone の Safari には録画し直す機能（captureStream）が無いが、iPhone の動画は MOV / MP4 なので困らない

/// メモリに読み込む箱の上限。メタデータの箱（moov など）は普通は数 MB まで
const _maxBoxBytes = 64 * 1024 * 1024;

Future<SanitizedVideo> removeVideoMetadata({
  required String sourcePath,
  required String name,
  required int size,
  required String mimeType,
  required int? durationMs,
  XFile? sourceFile,
}) async {
  if (sourceFile == null || !sourcePath.startsWith('blob:')) {
    throw ApiException(0, 'video_sanitize_failed', 'ブラウザ内の動画を開けませんでした');
  }

  final web.Blob original;
  try {
    original = await openLocalFile(sourcePath) as web.Blob;
  } catch (_) {
    throw ApiException(0, 'read_failed', '選んだ動画を開けませんでした。もう一度選び直してください。');
  }
  final mp4Name = _withExtension(safeVideoName(name), 'mp4');
  try {
    return await _scrub(original, mp4Name, durationMs);
  } catch (_) {}

  // MP4 / MOV でなかったとき（WebM など）は MP4 に録画し直してから、同じようにメタデータを消す
  try {
    final recorded = await _recordAsMp4(sourcePath, durationMs);
    return await _scrub(recorded, mp4Name, durationMs);
  } catch (_) {
    throw ApiException(
      0,
      'video_sanitize_failed',
      'この動画を MP4 に変換できませんでした。MP4 または MOV の動画をお試しください'
          '（WebM などは PC の Chrome / Edge で追加できます）。',
    );
  }
}

/// MP4 / MOV（[source]）のメタデータを消し、MP4 として返す。MP4 / MOV でなければ例外
Future<SanitizedVideo> _scrub(
  web.Blob source,
  String name,
  int? durationMs,
) async {
  String? outputUrl;
  try {
    final total = source.size;
    final replaced = <int, Uint8List>{};
    var sawMoov = false;
    var offset = 0;
    while (offset < total) {
      final head = await _read(
        source,
        offset,
        offset + 16 > total ? total : offset + 16,
      );
      final peek = readBoxHeader(head, 0, total - offset);
      final box = Mp4Box(offset, peek.size, peek.headerLength, peek.type);
      if (box.type == 'moov' || box.type == 'ftyp' || isMetadataBox(box.type)) {
        if (box.size > _maxBoxBytes) {
          throw const FormatException('メタデータが大きすぎます');
        }
        final bytes = await _read(source, box.offset, box.end);
        if (box.type == 'ftyp') {
          markAsMp4(bytes);
        } else if (box.type == 'moov') {
          scrubMoov(bytes);
          sawMoov = true;
        } else {
          blankBox(bytes, Mp4Box(0, box.size, box.headerLength, box.type));
        }
        replaced[box.offset] = bytes;
      }
      offset = box.end;
    }
    if (!sawMoov) throw const FormatException('MP4 / MOV 以外の動画です');

    final parts = <web.BlobPart>[];
    var pos = 0;
    for (final at in replaced.keys.toList()..sort()) {
      if (at > pos) parts.add(source.slice(pos, at));
      final bytes = replaced[at]!;
      parts.add(bytes.toJS);
      pos = at + bytes.length;
    }
    if (pos < total) parts.add(source.slice(pos, total));

    const outputType = 'video/mp4';
    final output = web.Blob(parts.toJS, web.BlobPropertyBag(type: outputType));
    if (output.size != total) throw StateError('大きさが変わりました');
    outputUrl = rememberLocalBlob(output);
    final url = outputUrl;
    return SanitizedVideo(
      path: url,
      name: name,
      size: output.size,
      mimeType: outputType,
      durationMs: durationMs,
      file: XFile(url, name: name, mimeType: outputType, length: output.size),
      cleanup: () async => forgetLocalBlob(url),
    );
  } catch (_) {
    if (outputUrl != null) forgetLocalBlob(outputUrl);
    rethrow;
  }
}

String _withExtension(String name, String extension) {
  final base = name.replaceFirst(RegExp(r'\.[^.]*$'), '');
  return '${base.isEmpty ? '動画' : base}.$extension';
}

/// ブラウザで再生できる動画（[url]）を、見えないところで再生しながら MP4 に録画し直す。
/// 動画の長さと同じだけ時間がかかる
Future<web.Blob> _recordAsMp4(String url, int? durationMs) async {
  const types = [
    'video/mp4;codecs=avc1.42E01E,mp4a.40.2',
    'video/mp4;codecs=avc1,mp4a.40.2',
    'video/mp4',
  ];
  final type = types.firstWhere(
    (t) => web.MediaRecorder.isTypeSupported(t),
    orElse: () => '',
  );
  if (type.isEmpty) throw UnsupportedError('このブラウザは MP4 に録画できません');

  final video = web.HTMLVideoElement()
    ..muted = true
    ..playsInline = true
    ..preload = 'auto'
    ..src = url;
  // 画面に載っていない動画は止められることがあるので、ほぼ見えない大きさで載せておく
  video.style.cssText = 'position:fixed;right:0;bottom:0;width:2px;height:2px;opacity:0.01;pointer-events:none;';
  web.document.body?.append(video);
  web.MediaStream? stream;
  try {
    await video.onLoadedMetadata.first.timeout(const Duration(seconds: 30));
    final seconds = video.duration.isFinite
        ? video.duration
        : (durationMs ?? 0) / 1000;

    await video.play().toDart;
    stream = video.captureStream();
    final recorder = web.MediaRecorder(
      stream,
      web.MediaRecorderOptions(mimeType: type, videoBitsPerSecond: 8000000),
    );
    final chunks = <web.Blob>[];
    final stopped = Completer<void>();
    recorder.ondataavailable = ((web.BlobEvent e) {
      if (e.data.size > 0) chunks.add(e.data);
    }).toJS;
    recorder.onstop = ((web.Event _) {
      if (!stopped.isCompleted) stopped.complete();
    }).toJS;
    void finish() {
      if (recorder.state != 'inactive') recorder.stop();
    }

    final ended = video.onEnded.listen((_) => finish());
    final failed = video.onError.listen((_) => finish());
    recorder.start(1000);
    video.currentTime = 0;
    try {
      await stopped.future.timeout(
        Duration(milliseconds: (seconds * 1000 * 2).round() + 60000),
      );
    } finally {
      await ended.cancel();
      await failed.cancel();
      finish();
    }
    if (video.error != null || chunks.isEmpty) throw StateError('録画できませんでした');
    return web.Blob(chunks.toJS, web.BlobPropertyBag(type: 'video/mp4'));
  } finally {
    final tracks = stream?.getTracks().toDart ?? const <web.MediaStreamTrack>[];
    for (final track in tracks) {
      track.stop();
    }
    video.pause();
    video.removeAttribute('src');
    video.load();
    video.remove();
  }
}

Future<Uint8List> _read(web.Blob blob, int start, int end) async {
  final buffer = await blob.slice(start, end).arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

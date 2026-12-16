import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import 'api.dart';
import 'mp4_metadata.dart';
import 'sanitized_video.dart';

const _channel = MethodChannel('kagi/video-sanitizer');

Future<SanitizedVideo> removeVideoMetadata({
  required String sourcePath,
  required String name,
  required int size,
  required String mimeType,
  required int? durationMs,
  XFile? sourceFile,
}) async {
  if (Platform.isIOS) {
    // iPhone 版（試し）: 写した動画（MOV / MP4）の写しを作り、撮影場所・日時・機種などの箱をその場で消す
    // （ブラウザ版と同じやり方。中身の映像は作り直さない）
    final copy = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'kagi-${DateTime.now().microsecondsSinceEpoch}.mp4',
    );
    await File(sourcePath).copy(copy.path);
    try {
      await _scrubFile(copy.path);
    } catch (_) {
      try {
        await copy.delete();
      } catch (_) {}
      throw ApiException(
        0,
        'video_sanitize_failed',
        'この動画は送れませんでした（MP4・MOV の動画を選んでください）',
      );
    }
    return SanitizedVideo(
      path: copy.path,
      name: _withExtension(safeVideoName(name), 'mp4'),
      size: await copy.length(),
      mimeType: 'video/mp4',
      durationMs: durationMs,
      cleanup: () async {
        try {
          if (await copy.exists()) await copy.delete();
        } catch (_) {}
      },
    );
  }
  if (!Platform.isAndroid) {
    throw ApiException(
      0,
      'video_sanitize_unsupported',
      'この端末では動画のメタデータ除去に対応していません。Android アプリをお使いください。',
    );
  }
  try {
    final result = await _channel
        .invokeMapMethod<String, dynamic>('stripMetadata', {
          'source': sourcePath,
        })
        .timeout(const Duration(hours: 5));
    final path = result?['path'] as String?;
    final outputSize = (result?['size'] as num?)?.toInt() ?? 0;
    if (path == null || outputSize <= 0) throw StateError('変換結果が空です');
    // 入れ直した MP4 にも、作った日時（mvhd など）や端末の情報が入りうるので、ブラウザ版と同じく消す
    try {
      await _scrubFile(path);
    } catch (_) {
      try {
        await File(path).delete();
      } catch (_) {}
      rethrow;
    }
    return SanitizedVideo(
      path: path,
      name: _withExtension(safeVideoName(name), 'mp4'),
      size: outputSize,
      mimeType: 'video/mp4',
      durationMs: durationMs,
      cleanup: () async {
        try {
          final file = File(path);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      },
    );
  } on PlatformException catch (error) {
    throw ApiException(
      0,
      'video_sanitize_failed',
      error.message ?? '動画のメタデータを除去できませんでした。別の動画形式をお試しください。',
    );
  } on TimeoutException {
    throw ApiException(0, 'video_sanitize_timeout', '動画の処理に時間がかかりすぎました');
  } catch (error) {
    if (error is ApiException) rethrow;
    throw ApiException(
      0,
      'video_sanitize_failed',
      '動画のメタデータを除去できませんでした。別の動画形式をお試しください。',
    );
  }
}

/// MP4 ファイルの一番外側の箱をたどり、moov とメタデータの箱をその場で書き換える（大きさは変えない）
Future<void> _scrubFile(String path) async {
  final file = await File(path).open(mode: FileMode.append);
  try {
    final total = await file.length();
    var offset = 0;
    var sawMoov = false;
    while (offset < total) {
      await file.setPosition(offset);
      final head = await file.read(offset + 16 > total ? total - offset : 16);
      final peek = readBoxHeader(head, 0, total - offset);
      final box = Mp4Box(offset, peek.size, peek.headerLength, peek.type);
      if (box.type == 'moov' || box.type == 'ftyp' || isMetadataBox(box.type)) {
        if (box.size > 64 * 1024 * 1024) {
          throw const FormatException('メタデータが大きすぎます');
        }
        await file.setPosition(box.offset);
        final bytes = await file.read(box.size);
        if (box.type == 'moov') {
          scrubMoov(bytes);
          sawMoov = true;
        } else if (box.type == 'ftyp') {
          markAsMp4(bytes);
        } else {
          blankBox(bytes, Mp4Box(0, box.size, box.headerLength, box.type));
        }
        await file.setPosition(box.offset);
        await file.writeFrom(bytes);
      }
      offset = box.end;
    }
    if (!sawMoov) throw const FormatException('MP4 ではありません');
  } finally {
    await file.close();
  }
}

String _withExtension(String name, String extension) {
  final base = name.replaceFirst(RegExp(r'\.[^.]*$'), '');
  return '${base.isEmpty ? '動画' : base}.$extension';
}

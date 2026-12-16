library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'background_work.dart';
import 'media.dart';
import 'web_blob.dart' show setPageBusy;

enum UploadStatus { waiting, uploading, done, failed, cancelled }

class UploadItem {
  UploadItem(this.picked);

  final PickedVideo picked;
  UploadStatus status = UploadStatus.waiting;
  MediaProgress? progress;

  bool stalled = false;
  String? error;

  /// 選んだ直後に作るサムネイル（できたら送信中の欄に出す）
  Uint8List? preview;
  Future<Uint8List?>? _previewJob;
  bool _cancelRequested = false;

  bool get active =>
      status == UploadStatus.waiting || status == UploadStatus.uploading;
}

class UploadQueue extends ChangeNotifier {
  UploadQueue._();

  static final UploadQueue instance = UploadQueue._();

  final List<UploadItem> _items = [];
  List<int>? _dek;
  bool _running = false;
  final _uploaded = StreamController<StoredVideo>.broadcast();

  List<UploadItem> get items => List.unmodifiable(_items);

  Stream<StoredVideo> get uploaded => _uploaded.stream;

  bool get busy => _items.any((i) => i.active);

  // 送信中はページを読み込み直さないよう、ページ（index.html の更新の仕組み）に知らせる
  @override
  void notifyListeners() {
    setPageBusy(busy);
    BackgroundWork.set('upload', busy);
    super.notifyListeners();
  }

  void add(List<PickedVideo> videos, List<int> dek) {
    if (videos.isEmpty) return;
    _dek = dek;
    _items.removeWhere((i) => !i.active && i.status != UploadStatus.failed);
    final added = videos.map(UploadItem.new).toList();
    _items.addAll(added);
    notifyListeners();
    // サムネイルは 1 本ずつ順に作る（まとめて作ると端末が重くなる）。送る前に先に始めて、すぐ出す
    for (final item in added) {
      final job = _previewChain.then((_) => Media.makePreview(item.picked));
      item._previewJob = job;
      _previewChain = job.then((jpeg) {
        if (jpeg != null && jpeg.isNotEmpty) {
          item.preview = jpeg;
          notifyListeners();
        }
      });
    }
    _pump();
  }

  void cancel(UploadItem item) {
    if (!item.active) return;
    item._cancelRequested = true;
    if (item.status == UploadStatus.waiting) {
      item.status = UploadStatus.cancelled;
    }
    notifyListeners();
  }

  void cancelAll() {
    for (final item in _items) {
      cancel(item);
    }
  }

  void clearFinished() {
    _items.removeWhere((i) => !i.active);
    notifyListeners();
  }

  void reset() {
    cancelAll();
    _items.clear();
    _thumbRetry.clear();
    _dek = null;
    notifyListeners();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        final next = _items.cast<UploadItem?>().firstWhere(
          (i) => i!.status == UploadStatus.waiting,
          orElse: () => null,
        );
        final dek = _dek;
        if (dek == null) break;
        if (next != null) {
          await _send(next, dek);
          continue;
        }
        // 送る物が無くなったら、送っている間に作れなかったサムネイルを 1 本ずつ作り直す。
        // 送った直後の作成がまだ途中の分は、終わるのを待ってから拾う。
        // その間に動画が足されたら、先にそちらを送る
        if (_thumbRetry.isNotEmpty) {
          await _thumbLater(_thumbRetry.removeAt(0), dek);
        } else if (_thumbTrying > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        } else {
          break;
        }
      }
    } finally {
      _running = false;
      if (!busy) _dek = null;
      notifyListeners();
    }
  }

  Future<void> _previewChain = Future<void>.value();

  final List<StoredVideo> _thumbRetry = [];
  int _thumbTrying = 0;

  // 送るときにサムネイルを作れなかったら（iPhone で大きい動画だと間に合わない）、
  // 端末に残した暗号文から作り直して保存し、一覧にすぐ出す
  Future<bool> _thumbLater(StoredVideo video, List<int> dek) async {
    try {
      final jpeg = await Media.makeThumbnailFor(video, dek);
      if (jpeg == null) return false;
      await Media.saveThumbnail(dek, video, jpeg);
      _uploaded.add(video.withThumbnail(jpeg));
      return true;
    } catch (_) {
      return false;
    }
  }

  // 送った直後に作ってみて、だめなら送り終わってからもう一度
  Future<void> _thumbNowOrLater(StoredVideo video, List<int> dek) async {
    _thumbTrying += 1;
    try {
      if (!await _thumbLater(video, dek)) _thumbRetry.add(video);
    } finally {
      _thumbTrying -= 1;
    }
  }

  Future<void> _send(UploadItem item, List<int> dek) async {
    item.status = UploadStatus.uploading;
    notifyListeners();
    try {
      final video = await Media.uploadVideo(
        dek: dek,
        picked: item.picked,
        preview: item._previewJob,
        shouldCancel: () => item._cancelRequested,
        onProgress: (p) {
          item.progress = p;
          notifyListeners();
        },
        onStall: (stalled) {
          item.stalled = stalled;
          notifyListeners();
        },
      );
      item.status = UploadStatus.done;
      item.stalled = false;
      _uploaded.add(video);
      if (kIsWeb && video.thumbnail == null) {
        unawaited(_thumbNowOrLater(video, dek));
      }
    } on ApiException catch (err) {
      item.status = err.code == 'cancelled'
          ? UploadStatus.cancelled
          : UploadStatus.failed;
      item.error = err.message;
    } catch (err) {
      item.status = UploadStatus.failed;
      item.error = '$err';
    }
    notifyListeners();
  }
}

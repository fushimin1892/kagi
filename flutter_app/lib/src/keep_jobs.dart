library;

// 「この端末に取っておく」を、再生画面から切り離して続ける（アプリ版）。
// 画面を閉じても、アプリを裏に回しても、取り寄せを続ける。取り寄せるのは暗号文のままなので、
// ロックしても続けてよい（中身は PIN を入れるまで読めない）。ログアウトでは止める

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'background_work.dart';
import 'media.dart';

class KeepJobs {
  const KeepJobs._();

  static final Map<String, ValueNotifier<double>> _progress = {};
  static final Map<String, Future<void>> _running = {};
  static final Set<String> _cancelled = {};

  /// 取り寄せ中なら、その進み具合（0〜1）
  static ValueNotifier<double>? progressOf(String videoId) =>
      _progress[videoId];

  static Future<void> start(StoredVideo video) {
    final running = _running[video.id];
    if (running != null) return running;
    final progress = _progress[video.id] = ValueNotifier<double>(0);
    _cancelled.remove(video.id);
    final reason = 'keep:${video.id}';
    unawaited(BackgroundWork.set(reason, true));
    final job =
        Media.keepOnDevice(
          video: video,
          shouldCancel: () => _cancelled.contains(video.id),
          onProgress: (p) => progress.value = p.ratio,
        ).whenComplete(() {
          _running.remove(video.id);
          _progress.remove(video.id);
          unawaited(BackgroundWork.set(reason, false));
        });
    _running[video.id] = job;
    return job;
  }

  static void cancelAll() {
    _cancelled.addAll(_running.keys);
  }
}

library;

import 'dart:io' show File;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../data.dart';
import '../format.dart';
import '../keep_jobs.dart';
import '../media.dart';
import '../session.dart';
import '../theme.dart';
import '../web_blob.dart';
import '../widgets/ui.dart';
import '../widgets/video_controls.dart';
import 'share_create_screen.dart';

class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({super.key, required this.video});

  final StoredVideo video;

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  VideoPlayerController? _controller;
  StreamHandle? _handle;
  MediaProgress? _progress;
  String? _error;
  String? _info;
  bool _cancelled = false;
  bool _started = false;
  bool _saving = false;

  double _kept = 0;

  bool _fullscreen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _openStream();
    _refreshKept();
    if (!kIsWeb) _resumeKeepView();
  }

  Future<void> _refreshKept() async {
    try {
      final ratio = await Media.cachedRatio(widget.video);
      if (mounted) setState(() => _kept = ratio);
    } catch (_) {}
  }

  Future<void> _openStream({bool downloadAll = false}) async {
    final dek = SessionScope.of(context).dek;
    if (dek == null) return;
    // 送った直後は端末にある元のファイルをそのまま再生する（読み込みを待たない）
    final local = downloadAll ? null : Media.localOriginal(widget.video.id);
    if (local != null) {
      try {
        await _attach(
          kIsWeb
              ? VideoPlayerController.networkUrl(Uri.parse(local))
              : VideoPlayerController.file(File(local)),
        );
        return;
      } catch (_) {
        if (!mounted || _cancelled) return;
      }
    }
    StreamHandle? handle;
    try {
      handle = await Media.startStream(
        video: widget.video,
        dek: dek,
        downloadAll: downloadAll,
        shouldCancel: () => _cancelled,
        onProgress: (p) {
          if (mounted && !_cancelled) setState(() => _progress = p);
        },
      );
      if (!mounted || _cancelled) {
        await Media.stopStream(handle);
        return;
      }
      _handle = handle;
      if (kIsWeb) setState(() => _progress = null);
      await _attach(VideoPlayerController.networkUrl(Uri.parse(handle.url)));
    } catch (err) {
      final streamed =
          kIsWeb && handle != null && !handle.url.startsWith('blob:');
      if (streamed && !downloadAll && mounted && !_cancelled) {
        await Media.stopStream(handle);
        _handle = null;
        return _openStream(downloadAll: true);
      }
      if (mounted && !_cancelled) {
        setState(() => _error = _explainPlayError(err));
      }
    }
  }

  // 再生できなかった理由を分かるように伝える。iPhone の「高効率」で撮った動画（H.265 / HEVC）は、
  // Windows のパソコンなど一部のブラウザでは再生できない（動画は壊れていない）
  String _explainPlayError(Object err) {
    final text = '$err';
    final mediaError =
        text.contains('MediaError') ||
        text.contains('VideoError') ||
        text.contains('MEDIA_ERR') ||
        text.contains('Format error') ||
        text.contains('NotSupported') ||
        text.contains('unsupported');
    if (!kIsWeb || !mediaError) return text;
    return 'このブラウザでは再生できませんでした。\n\niPhone の「高効率」で撮った動画（H.265）は、Windows などでは再生できません（動画は壊れていません）。「設定 → カメラ → フォーマット → 互換性優先」で撮ると、どこでも再生できます。\n（$text）';
  }

  Future<void> _attach(VideoPlayerController controller) async {
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
    if (!mounted || _cancelled) {
      await controller.dispose();
      return;
    }
    final previous = _controller;
    setState(() => _controller = controller);
    await previous?.dispose();
    await controller.play();
    _makeThumbnailIfMissing(controller);
  }

  Future<void> _makeThumbnailIfMissing(VideoPlayerController controller) async {
    if (!kIsWeb || widget.video.thumbnail != null || !widget.video.readable) {
      return;
    }
    final dek = SessionScope.of(context).dek;
    final data = DataScope.of(context);
    if (dek == null) return;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted || _cancelled || _controller != controller) return;
    if (controller.value.position <= Duration.zero) return;
    try {
      final jpeg = await captureVideoFrame();
      if (jpeg == null || !mounted || _cancelled) return;
      await Media.saveThumbnail(dek, widget.video, jpeg);
      await data.refreshVideos();
    } catch (_) {}
  }

  ValueNotifier<double>? _keepProgress;

  // ほかの画面で始めた取り寄せの続きも、ここに出す
  void _followKeep() {
    final progress = KeepJobs.progressOf(widget.video.id);
    if (progress == null || identical(progress, _keepProgress)) return;
    _keepProgress?.removeListener(_onKeepProgress);
    _keepProgress = progress..addListener(_onKeepProgress);
    _onKeepProgress();
  }

  void _onKeepProgress() {
    final value = _keepProgress?.value;
    if (value != null && mounted) setState(() => _kept = value);
  }

  Future<void> _resumeKeepView() async {
    _followKeep();
    final progress = _keepProgress;
    if (progress == null) return;
    setState(() => _saving = true);
    // 終わるのを待つ
    while (KeepJobs.progressOf(widget.video.id) != null) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
    }
    await _refreshKept();
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _keepOnDevice() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
      _info = null;
    });
    try {
      if (kIsWeb) {
        await Media.keepOnDevice(
          video: widget.video,
          handle: _handle,
          shouldCancel: () => _cancelled,
          onProgress: (p) {
            if (mounted) setState(() => _kept = p.ratio);
          },
        );
      } else {
        // アプリ版は画面から切り離して続ける（閉じても、裏に回しても止まらない）
        final job = KeepJobs.start(widget.video);
        _followKeep();
        await job;
      }
      if (!mounted || _cancelled) return;
      setState(() {
        _saving = false;
        _kept = 1;
        _info = 'この端末に取っておきました。次からは通信なしで再生できます。';
      });
    } catch (err) {
      if (mounted && !_cancelled) {
        setState(() {
          _saving = false;
          _error = '$err';
        });
      }
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    _keepProgress?.removeListener(_onKeepProgress);
    _controller?.dispose();
    Media.stopStream(_handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final controller = _controller;
    final progress = _progress;

    if (_fullscreen && controller != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _fullscreen = false);
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Center(
              child: KagiVideoPlayer(
                controller: controller,
                fullscreen: true,
                onToggleFullscreen: () => setState(() => _fullscreen = false),
              ),
            ),
          ),
        ),
      );
    }

    return KagiScreen(
      children: [
        KagiTopBar(onBack: () => Navigator.of(context).pop(), title: '再生'),
        KagiBanner(_error, kind: BannerKind.error),
        KagiBanner(_info, kind: BannerKind.ok),
        if (controller != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(KagiRadius.md),
            child: KagiVideoPlayer(
              controller: controller,
              onToggleFullscreen: () => setState(() => _fullscreen = true),
            ),
          )
        else if (_error == null)
          const _Preparing(),
        if (controller != null && _kept < 1)
          _LoadStatus(controller: controller),
        if (progress != null) ...[
          SizedBox(height: space(3)),
          KagiProgress(
            value: progress.ratio,
            label: progress.phase == 'download' ? '取得中' : '復号中',
          ),
        ],
        SizedBox(height: space(5)),
        Text(
          video.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        SizedBox(height: space(3)),
        Wrap(
          spacing: space(2),
          runSpacing: space(2),
          children: [
            KagiPill(formatBytes(video.shownSize)),
            if (video.durationMs != null)
              KagiPill(formatDuration(video.durationMs)),
            KagiPill(video.mimeType),
            KagiPill(relativeTime(video.createdAt)),
          ],
        ),
        SizedBox(height: space(4)),
        KagiButton(
          label: '共有リンクを作る',
          icon: '🔗',
          onPressed: () => Navigator.of(context).pushReplacement(
            KagiRoute(builder: (_) => ShareCreateScreen(video: video)),
          ),
        ),
        if (!kIsWeb ||
            (_handle != null && !_handle!.url.startsWith('blob:'))) ...[
          SizedBox(height: space(3)),
          KagiButton(
            label: _kept >= 1
                ? 'この端末に取ってあります（通信なしで見られます）'
                : (_saving
                      ? '取っておいています… ${(_kept * 100).floor()}%'
                      : 'この端末に取っておく（圏外でも見られる）'),
            variant: KagiButtonVariant.ghost,
            busy: _saving,
            onPressed: _saving || _kept >= 1 ? null : _keepOnDevice,
          ),
        ],
        SizedBox(height: space(4)),
        Text(
          '見る所だけ取り寄せ、端末の中で復号して再生しています。\nサーバーは中身を見られません。',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _Preparing extends StatelessWidget {
  const _Preparing();

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        padding: EdgeInsets.all(space(4)),
        decoration: BoxDecoration(
          color: KagiColors.of(context).panel,
          border: Border.all(color: KagiColors.of(context).line),
          borderRadius: BorderRadius.circular(KagiRadius.md),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 32,
              height: 32,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: KagiColors.of(context).accent,
              ),
            ),
            SizedBox(height: space(3)),
            Text(
              '動画を読み込んでいます…',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            SizedBox(height: space(2)),
            Text(
              '暗号文を取り寄せ、この端末の中で復号しています。\nサーバーは鍵を持っていません。',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadStatus extends StatelessWidget {
  const _LoadStatus({required this.controller});

  final VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, v, _) {
        final known = v.duration > Duration.zero;
        if (!known && !v.isBuffering) return const SizedBox.shrink();
        final ratio = bufferedRatio(v);
        if (known && ratio >= 0.999) return const SizedBox.shrink();
        final pct = (ratio * 100).floor();
        final waiting = v.isBuffering || (known && ratio == 0);
        return Padding(
          padding: EdgeInsets.only(top: space(2)),
          child: Row(
            children: [
              if (waiting) ...[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: KagiColors.of(context).accent,
                  ),
                ),
                SizedBox(width: space(2)),
              ],
              Expanded(
                child: Text(
                  known ? '読み込み $pct%（残り ${100 - pct}%）' : '読み込み中…',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

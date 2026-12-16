library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../theme.dart';

const List<double> kPlaybackSpeeds = [0.5, 1.0, 1.25, 1.5, 2.0];

const Duration _autoHide = Duration(seconds: 3);

const Duration _skip = Duration(seconds: 10);

double bufferedRatio(VideoPlayerValue v) {
  final total = v.duration.inMilliseconds;
  if (total <= 0) return 0;
  var end = 0;
  for (final r in v.buffered) {
    if (r.end.inMilliseconds > end) end = r.end.inMilliseconds;
  }
  return (end / total).clamp(0.0, 1.0);
}

String _clock(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

class KagiVideoPlayer extends StatefulWidget {
  const KagiVideoPlayer({
    super.key,
    required this.controller,
    this.fullscreen = false,
    this.onToggleFullscreen,
  });

  final VideoPlayerController controller;

  final bool fullscreen;

  final VoidCallback? onToggleFullscreen;

  @override
  State<KagiVideoPlayer> createState() => _KagiVideoPlayerState();
}

class _KagiVideoPlayerState extends State<KagiVideoPlayer> {
  bool _visible = true;
  Timer? _hideTimer;

  VideoPlayerController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_autoHide, () {
      if (mounted && _c.value.isPlaying) setState(() => _visible = false);
    });
  }

  void _poke() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  Future<void> _togglePlay() async {
    final v = _c.value;
    if (v.isPlaying) {
      await _c.pause();
    } else {
      if (v.duration > Duration.zero && v.position >= v.duration) {
        await _c.seekTo(Duration.zero);
      }
      await _c.play();
    }
    _poke();
  }

  Future<void> _seekBy(Duration delta) async {
    final v = _c.value;
    var to = v.position + delta;
    if (to < Duration.zero) to = Duration.zero;
    if (v.duration > Duration.zero && to > v.duration) to = v.duration;
    await _c.seekTo(to);
    _poke();
  }

  Future<void> _pickSpeed() async {
    final current = _c.value.playbackSpeed;
    final picked = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: KagiColors.of(context).panel,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.all(space(4)),
              child: Text('再生速度', style: Theme.of(ctx).textTheme.titleMedium),
            ),
            for (final s in kPlaybackSpeeds)
              ListTile(
                title: Text(s == 1.0 ? '標準（1×）' : '$s×'),
                trailing: (s - current).abs() < 0.01
                    ? Icon(Icons.check, color: KagiColors.of(context).accent)
                    : null,
                onTap: () => Navigator.pop(ctx, s),
              ),
            SizedBox(height: space(2)),
          ],
        ),
      ),
    );
    if (picked != null) await _c.setPlaybackSpeed(picked);
    _poke();
  }

  Future<void> _toggleMute() async {
    await _c.setVolume(_c.value.volume > 0 ? 0 : 1);
    _poke();
  }

  void _toggleFullscreen() {
    widget.onToggleFullscreen?.call();
    _poke();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: _c,
      builder: (context, v, _) {
        final aspect = v.aspectRatio == 0 ? 16 / 9 : v.aspectRatio;
        return AspectRatio(
          aspectRatio: aspect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: Colors.black, child: VideoPlayer(_c)),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_visible) {
                    setState(() => _visible = false);
                  } else {
                    _poke();
                  }
                },
                onDoubleTap: _togglePlay,
              ),
              if (v.isBuffering)
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              IgnorePointer(
                ignoring: !_visible,
                child: AnimatedOpacity(
                  opacity: _visible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: _Overlay(
                    value: v,
                    fullscreen: widget.fullscreen,
                    onTogglePlay: _togglePlay,
                    onBack: () => _seekBy(-_skip),
                    onForward: () => _seekBy(_skip),
                    onSeek: (d) async {
                      await _c.seekTo(d);
                      _poke();
                    },
                    onDragStart: () => _hideTimer?.cancel(),
                    onSpeed: _pickSpeed,
                    onMute: _toggleMute,
                    onFullscreen: widget.onToggleFullscreen == null
                        ? null
                        : _toggleFullscreen,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Overlay extends StatelessWidget {
  const _Overlay({
    required this.value,
    required this.fullscreen,
    required this.onTogglePlay,
    required this.onBack,
    required this.onForward,
    required this.onSeek,
    required this.onDragStart,
    required this.onSpeed,
    required this.onMute,
    required this.onFullscreen,
  });

  final VideoPlayerValue value;
  final bool fullscreen;
  final VoidCallback onTogglePlay;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onDragStart;
  final VoidCallback onSpeed;
  final VoidCallback onMute;
  final VoidCallback? onFullscreen;

  @override
  Widget build(BuildContext context) {
    final duration = value.duration;
    final position = value.position > duration ? duration : value.position;
    final total = duration.inMilliseconds.toDouble();
    final speed = value.playbackSpeed;

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x66000000),
            Color(0x00000000),
            Color(0x00000000),
            Color(0xAA000000),
          ],
          stops: [0, 0.25, 0.6, 1],
        ),
      ),
      child: Stack(
        children: [
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _RoundButton(
                  icon: Icons.replay_10,
                  label: '10 秒戻る',
                  onPressed: onBack,
                ),
                SizedBox(width: space(6)),
                _RoundButton(
                  icon: value.isPlaying ? Icons.pause : Icons.play_arrow,
                  label: value.isPlaying ? '一時停止' : '再生',
                  onPressed: onTogglePlay,
                  big: true,
                ),
                SizedBox(width: space(6)),
                _RoundButton(
                  icon: Icons.forward_10,
                  label: '10 秒進む',
                  onPressed: onForward,
                ),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(space(3), 0, space(1), space(1)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      activeTrackColor: KagiColors.of(context).accent,
                      inactiveTrackColor: const Color(0x55FFFFFF),
                      thumbColor: Colors.white,
                      secondaryActiveTrackColor: const Color(0x99FFFFFF),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 7,
                      ),
                    ),
                    child: Slider(
                      secondaryTrackValue: total <= 0
                          ? null
                          : bufferedRatio(value) * total,
                      value: total <= 0
                          ? 0
                          : position.inMilliseconds.clamp(0, total).toDouble(),
                      max: total <= 0 ? 1 : total,
                      semanticFormatterCallback: (_) =>
                          '${_clock(position)} / ${_clock(duration)}',
                      onChangeStart: (_) => onDragStart(),
                      onChanged: total <= 0
                          ? null
                          : (ms) => onSeek(Duration(milliseconds: ms.round())),
                    ),
                  ),
                  Row(
                    children: [
                      SizedBox(width: space(2)),
                      Text(
                        '${_clock(position)} / ${_clock(duration)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: onSpeed,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          minimumSize: const Size(48, 40),
                        ),
                        child: Semantics(
                          label: '再生速度 $speed 倍',
                          excludeSemantics: true,
                          child: Text(
                            '${speed == speed.roundToDouble() ? speed.toInt() : speed}×',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: value.volume > 0 ? '消音' : '音を出す',
                        onPressed: onMute,
                        color: Colors.white,
                        icon: Icon(
                          value.volume > 0 ? Icons.volume_up : Icons.volume_off,
                        ),
                      ),
                      if (onFullscreen != null)
                        IconButton(
                          tooltip: fullscreen ? '全画面を終える' : '全画面',
                          onPressed: onFullscreen,
                          color: Colors.white,
                          icon: Icon(
                            fullscreen
                                ? Icons.fullscreen_exit
                                : Icons.fullscreen,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.big = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final size = big ? 64.0 : 48.0;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      // 中の InkWell の「押す」は excludeSemantics で隠れるので、ここで読み上げ側に渡す
      onTap: onPressed,
      child: Material(
        color: const Color(0x66000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, color: Colors.white, size: big ? 36 : 26),
          ),
        ),
      ),
    );
  }
}

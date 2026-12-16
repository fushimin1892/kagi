library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../media.dart';
import '../session.dart';
import '../theme.dart';
import '../uploads.dart';
import '../widgets/ui.dart';
import 'share_create_screen.dart';
import 'shares_screen.dart';
import 'video_player_screen.dart';

class VideosScreen extends StatefulWidget {
  const VideosScreen({super.key});

  @override
  State<VideosScreen> createState() => _VideosScreenState();
}

class _VideosScreenState extends State<VideosScreen> {
  final _queue = UploadQueue.instance;
  StreamSubscription<StoredVideo>? _uploaded;
  String? _error;

  @override
  void initState() {
    super.initState();
    _uploaded = _queue.uploaded.listen((video) {
      if (mounted) DataScope.of(context).addVideo(video);
    });
  }

  @override
  void dispose() {
    _uploaded?.cancel();
    _autoScroll?.cancel();
    _list.dispose();
    super.dispose();
  }

  bool _picking = false;

  Future<void> _startUpload() async {
    final dek = SessionScope.of(context).dek;
    // 素早く 2 回押しても、動画を選ぶ画面が 2 回開かないようにする
    if (dek == null || _picking) return;
    _picking = true;
    setState(() => _error = null);

    List<PickedVideo> picked;
    try {
      picked = await Media.pickVideos();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
      return;
    } finally {
      _picking = false;
    }
    if (picked.isEmpty) return;
    _queue.add(picked, dek);
  }

  bool _selecting = false;
  final Set<String> _selected = {};

  void _startSelecting([StoredVideo? first]) {
    setState(() {
      _selecting = true;
      if (first != null) _selected.add(first.id);
    });
  }

  void _stopSelecting() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggle(StoredVideo video) {
    setState(() {
      if (!_selected.remove(video.id)) _selected.add(video.id);
    });
  }

  // 長押ししたまま指を滑らせると、通った動画をまとめて選ぶ（写真アプリと同じ）。
  // 選んでいない動画から始めたら足し、選んだ動画から始めたら外す
  final _list = ScrollController();
  final _listKey = GlobalKey();
  final Map<String, GlobalKey> _cardKeys = {};
  int? _dragAnchor;
  Set<String> _dragBase = {};
  bool _dragAdds = true;
  Offset? _dragPos;
  List<StoredVideo> _dragVideos = const [];
  Timer? _autoScroll;

  GlobalKey _cardKey(String id) => _cardKeys.putIfAbsent(id, GlobalKey.new);

  int? _indexAt(Offset global) {
    for (var i = 0; i < _dragVideos.length; i++) {
      final box = _cardKeys[_dragVideos[i].id]?.currentContext
          ?.findRenderObject();
      if (box is! RenderBox || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (global.dy >= top && global.dy < top + box.size.height) return i;
    }
    return null;
  }

  void _applyDrag(int current) {
    final anchor = _dragAnchor;
    if (anchor == null) return;
    final lo = anchor < current ? anchor : current;
    final hi = anchor < current ? current : anchor;
    final range = {for (var i = lo; i <= hi; i++) _dragVideos[i].id};
    _selected
      ..clear()
      ..addAll(
        _dragAdds ? _dragBase.union(range) : _dragBase.difference(range),
      );
  }

  void _dragStart(List<StoredVideo> videos, int index, Offset pos) {
    _dragVideos = videos;
    _dragPos = pos;
    setState(() {
      _selecting = true;
      _dragBase = {..._selected};
      _dragAdds = !_selected.contains(videos[index].id);
      _dragAnchor = index;
      _applyDrag(index);
    });
  }

  void _dragMove(Offset pos) {
    if (_dragAnchor == null) return;
    _dragPos = pos;
    final i = _indexAt(pos);
    if (i != null) setState(() => _applyDrag(i));
    _autoScroll ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _scrollWhileDragging(),
    );
  }

  void _dragEnd() {
    _dragAnchor = null;
    _dragPos = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  // 指が一覧の上端・下端の近くにあれば、一覧を送りながら選び続ける
  void _scrollWhileDragging() {
    final pos = _dragPos;
    final box = _listKey.currentContext?.findRenderObject();
    if (pos == null || box is! RenderBox || !_list.hasClients) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    const edge = 64.0;
    var delta = 0.0;
    if (pos.dy < top + edge) {
      delta = -(top + edge - pos.dy) / 4;
    } else if (pos.dy > bottom - edge) {
      delta = (pos.dy - (bottom - edge)) / 4;
    }
    if (delta == 0) return;
    final p = _list.position;
    final to = (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (to == p.pixels) return;
    _list.jumpTo(to);
    final i = _indexAt(pos);
    if (i != null) setState(() => _applyDrag(i));
  }

  List<StoredVideo> _chosen(DataController data) =>
      data.videos.where((v) => _selected.contains(v.id)).toList();

  Future<void> _shareSelected() async {
    final chosen = _chosen(DataScope.of(context))
        .where((v) => v.readable)
        .toList();
    if (chosen.isEmpty) return;
    await Navigator.of(context)
        .push(KagiRoute(builder: (_) => ShareCreateScreen(videos: chosen)));
    if (mounted) _stopSelecting();
  }

  Future<void> _deleteSelected() async {
    final data = DataScope.of(context);
    final chosen = _chosen(data);
    if (chosen.isEmpty) return;
    final ok = await _confirmDelete(chosen);
    if (!ok || !mounted) return;
    try {
      for (final v in chosen) {
        await data.removeVideo(v);
      }
      if (mounted) _stopSelecting();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  Future<bool> _confirmDelete(List<StoredVideo> videos) async {
    final what = videos.length == 1
        ? '「${videos.first.name}」'
        : '選んだ ${videos.length} 本';
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('動画を削除'),
        content: Text('$whatを削除します。共有リンクに入れている動画は、そのリンクを削除するまでリンクからは見られます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              '削除',
              style: TextStyle(color: KagiColors.of(context).danger),
            ),
          ),
        ],
      ),
    );
    return yes == true;
  }

  @override
  Widget build(BuildContext context) {
    final data = DataScope.of(context);
    if (data.loading) return const KagiLoading(label: '読み込んでいます…');

    // 上の欄（題名・送信中の欄・追加ボタン）は画面の 6 割まで。送信中の欄が長くなったり、
    // 文字を大きくする設定で高くなったりしたときは、題名と送信中の欄だけを流せるようにする。
    // 「動画を追加」ボタンは、いつも見えるままにする
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.6),
            child: Padding(
              padding: EdgeInsets.fromLTRB(space(5), space(2), space(5), 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '動画',
                                      style: Theme.of(context)
                                          .textTheme
                                          .displayLarge,
                                    ),
                                    Text(
                                      '${data.videos.length} 本',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                              if (_selecting)
                                TextButton(
                                  onPressed: () => setState(() {
                                    if (_selected.length ==
                                        data.videos.length) {
                                      _selected.clear();
                                    } else {
                                      _selected
                                        ..clear()
                                        ..addAll(data.videos.map((v) => v.id));
                                    }
                                  }),
                                  child: Text(
                                    _selected.length == data.videos.length
                                        ? '選択解除'
                                        : 'すべて選択',
                                  ),
                                ),
                              if (data.videos.isNotEmpty)
                                TextButton(
                                  onPressed: _selecting
                                      ? _stopSelecting
                                      : _startSelecting,
                                  child: Text(_selecting ? '完了' : '選択'),
                                ),
                              if (!_selecting)
                                OutlinedButton(
                                  onPressed: () => Navigator.of(context).push(
                                    KagiRoute(
                                      builder: (_) => const SharesScreen(),
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 36),
                                    padding: EdgeInsets.symmetric(
                                      horizontal: space(3),
                                    ),
                                    foregroundColor: KagiHues.text(
                                      context,
                                      KagiHues.shares,
                                    ),
                                    side: BorderSide(
                                      color: KagiHues.shares.withValues(
                                        alpha: 0.5,
                                      ),
                                    ),
                                    textStyle: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  child: const Text('共有リンク'),
                                ),
                            ],
                          ),
                          SizedBox(height: space(4)),
                          if (data.offline)
                            const KagiBanner(
                              'オフラインのため、前回の一覧を表示しています。',
                              kind: BannerKind.warn,
                            ),
                          KagiBanner(
                            _error ?? data.error,
                            kind: BannerKind.error,
                          ),
                          ListenableBuilder(
                            listenable: _queue,
                            builder: (context, _) =>
                                _UploadQueueCard(queue: _queue),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(bottom: space(4)),
                    child: Column(
                      children: [
                        KagiButton(
                          label: '動画を追加（まとめて選べます）',
                          icon: '＋',
                          onPressed: _startUpload,
                        ),
                        SizedBox(height: space(2)),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.lock_outline,
                              size: 14,
                              color: KagiColors.of(context).textFaint,
                            ),
                            SizedBox(width: space(1.5)),
                            Flexible(
                              child: Text(
                                '撮影場所などを消し、端末で暗号化して送ります',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: data.refreshVideos,
              color: KagiColors.of(context).accent,
              backgroundColor: KagiColors.of(context).panel,
              child: data.videos.isEmpty
                  ? KagiCenteredScroll(
                      padding: EdgeInsets.symmetric(horizontal: space(5)),
                      child: const KagiEmpty(
                        color: KagiHues.videos,
                        icon: Icons.movie_outlined,
                        title: '動画はまだありません',
                      ),
                    )
                  : ListView.builder(
                      key: _listKey,
                      controller: _list,
                      padding: EdgeInsets.fromLTRB(
                        space(5),
                        0,
                        space(5),
                        space(8),
                      ),
                      itemCount: data.videos.length,
                      itemBuilder: (_, i) {
                        final video = data.videos[i];
                        return _VideoCard(
                          key: _cardKey(video.id),
                          video: video,
                          selecting: _selecting,
                          selected: _selected.contains(video.id),
                          onTap: _selecting
                              ? () => _toggle(video)
                              : video.readable
                              ? () => Navigator.of(context).push(
                                  KagiRoute(
                                    builder: (_) =>
                                        VideoPlayerScreen(video: video),
                                  ),
                                )
                              : null,
                          onLongPressStart: (d) =>
                              _dragStart(data.videos, i, d.globalPosition),
                          onLongPressMove: (d) => _dragMove(d.globalPosition),
                          onLongPressEnd: _dragEnd,
                        );
                      },
                    ),
            ),
          ),
          if (_selecting)
            KagiSelectionBar(
              count: _selected.length,
              emptyLabel: '動画を選んでください',
              onDelete: _selected.isEmpty ? null : _deleteSelected,
              primaryLabel: 'まとめて共有',
              onPrimary: _selected.isEmpty ? null : _shareSelected,
            )
          else if (data.videos.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: space(2)),
              child: Text(
                '長押しで選択・そのまま指を滑らせるとまとめて選択',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _VideoCard extends StatelessWidget {
  const _VideoCard({
    super.key,
    required this.video,
    this.onTap,
    this.onLongPressStart,
    this.onLongPressMove,
    this.onLongPressEnd,
    this.selecting = false,
    this.selected = false,
  });

  final StoredVideo video;
  final bool selecting;
  final bool selected;
  final VoidCallback? onTap;
  final GestureLongPressStartCallback? onLongPressStart;
  final GestureLongPressMoveUpdateCallback? onLongPressMove;
  final VoidCallback? onLongPressEnd;

  @override
  Widget build(BuildContext context) {
    // 余白（下の隙間）も含めて指の位置を調べるので、Padding ごと包む
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: onLongPressStart,
      onLongPressMoveUpdate: onLongPressMove,
      onLongPressEnd: onLongPressEnd == null ? null : (_) => onLongPressEnd!(),
      onLongPressCancel: onLongPressEnd,
      child: Padding(
        padding: EdgeInsets.only(bottom: space(2.5)),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(KagiRadius.lg),
          child: Container(
            padding: EdgeInsets.all(space(3.5)),
            decoration: BoxDecoration(
              color: selected
                  ? KagiColors.of(context).accent.withValues(alpha: 0.12)
                  : KagiColors.of(context).panel,
              border: Border.all(
                color: selected
                    ? KagiColors.of(context).accent
                    : KagiColors.of(context).line,
              ),
              borderRadius: BorderRadius.circular(KagiRadius.lg),
            ),
            child: Row(
              children: [
                if (selecting)
                  Padding(
                    padding: EdgeInsets.only(right: space(3)),
                    child: Icon(
                      selected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      color: selected
                          ? KagiColors.of(context).accent
                          : KagiColors.of(context).textDim,
                      semanticLabel: selected ? '選択中' : '未選択',
                    ),
                  ),
                Container(
                  width: 72,
                  height: 52,
                  margin: EdgeInsets.only(right: space(3.5)),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: KagiColors.of(context).panel2,
                    borderRadius: BorderRadius.circular(KagiRadius.md),
                  ),
                  child: video.thumbnail == null
                      ? Icon(
                          video.readable
                              ? Icons.play_arrow
                              : Icons.warning_amber,
                          color: KagiColors.of(context).textDim,
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.memory(
                              video.thumbnail!,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) => Icon(
                                Icons.play_arrow,
                                color: KagiColors.of(context).textDim,
                              ),
                            ),
                            const Center(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Color(0x88000000),
                                  shape: BoxShape.circle,
                                ),
                                child: Padding(
                                  padding: EdgeInsets.all(2),
                                  child: Icon(
                                    Icons.play_arrow,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        video.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      SizedBox(height: space(1.5)),
                      Wrap(
                        spacing: space(2),
                        runSpacing: space(1),
                        children: [
                          KagiPill(formatBytes(video.shownSize)),
                          if (video.durationMs != null)
                            KagiPill(formatDuration(video.durationMs)),
                          if (video.shareCount > 0)
                            KagiPill(
                              '共有 ${video.shareCount}',
                              tint: KagiColors.of(context).accent,
                            ),
                        ],
                      ),
                      SizedBox(height: space(1.5)),
                      Text(
                        relativeTime(video.createdAt),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UploadQueueCard extends StatefulWidget {
  const _UploadQueueCard({required this.queue});

  final UploadQueue queue;

  @override
  State<_UploadQueueCard> createState() => _UploadQueueCardState();
}

class _UploadQueueCardState extends State<_UploadQueueCard> {
  // 畳むと、全体の進み具合だけを 1 行で出す（一覧を広く見られる）
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    final queue = widget.queue;
    final items = queue.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final total = items.length;
    final finished = items.where((i) => !i.active).length;

    // 全体の進み具合（終わった動画の大きさ + 送っている動画の送れた分）
    var totalBytes = 0;
    var doneBytes = 0;
    UploadItem? current;
    for (final item in items) {
      if (item.status == UploadStatus.cancelled) continue;
      totalBytes += item.picked.size;
      if (item.status == UploadStatus.done) {
        doneBytes += item.picked.size;
      } else if (item.status == UploadStatus.uploading) {
        current = item;
        doneBytes += item.progress?.done ?? 0;
      }
    }

    return KagiCard(
      borderColor: KagiColors.of(context).accent.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => _collapsed = !_collapsed),
                  borderRadius: BorderRadius.circular(KagiRadius.md),
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: space(1)),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            queue.busy
                                ? '暗号化して送信中（$total 本中 ${finished + 1} 本目）'
                                : '送信が終わりました',
                            style: text.titleMedium,
                          ),
                        ),
                        Icon(
                          _collapsed ? Icons.expand_more : Icons.expand_less,
                          size: 20,
                          color: KagiColors.of(context).textDim,
                          semanticLabel: _collapsed ? '広げる' : '畳む',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (queue.busy)
                TextButton(
                  onPressed: queue.cancelAll,
                  child: const Text('すべて中止'),
                )
              else
                TextButton(
                  onPressed: queue.clearFinished,
                  child: const Text('閉じる'),
                ),
            ],
          ),
          if (_collapsed) ...[
            if (queue.busy && totalBytes > 0)
              KagiProgress(
                value: doneBytes / totalBytes,
                label: current?.picked.name ?? '送信中',
                trailing:
                    '${formatBytes(doneBytes)} / ${formatBytes(totalBytes)}',
              ),
          ] else ...[
            for (final item in items) _UploadRow(item: item, queue: queue),
            if (queue.busy) ...[
              SizedBox(height: space(2)),
              Text(
                kIsWeb
                    ? '他のアプリに切り替えると一時停止し、Kagi に戻ると続きから再開します。'
                    : '他のアプリに切り替えても送信は続きます。',
                style: text.bodySmall,
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _UploadRow extends StatelessWidget {
  const _UploadRow({required this.item, required this.queue});

  final UploadItem item;
  final UploadQueue queue;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final p = item.progress;
    final String status = switch (item.status) {
      UploadStatus.waiting => '待機中',
      UploadStatus.uploading => item.stalled ? '通信を待っています…' : '送信中',
      UploadStatus.done => '完了',
      UploadStatus.failed => '失敗: ${item.error ?? ''}',
      UploadStatus.cancelled => '中止しました',
    };
    final color = switch (item.status) {
      UploadStatus.failed => KagiColors.of(context).danger,
      UploadStatus.done => KagiColors.of(context).ok,
      _ => KagiColors.of(context).textDim,
    };

    return Padding(
      padding: EdgeInsets.only(top: space(3)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Padding(
                padding: EdgeInsets.only(right: space(2)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 48,
                    height: 36,
                    child: item.preview == null
                        ? ColoredBox(
                            color: KagiColors.of(context).textDim
                                .withValues(alpha: 0.15),
                            child: Icon(
                              Icons.movie_outlined,
                              size: 18,
                              color: KagiColors.of(context).textDim,
                            ),
                          )
                        : Image.memory(
                            item.preview!,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          ),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  item.picked.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge,
                ),
              ),
              Text(formatBytes(item.picked.size), style: text.bodySmall),
              if (item.active)
                IconButton(
                  tooltip: 'この動画の送信を中止',
                  onPressed: () => queue.cancel(item),
                  icon: const Icon(Icons.close, size: 18),
                  color: KagiColors.of(context).textDim,
                ),
            ],
          ),
          if (item.status == UploadStatus.uploading)
            KagiProgress(
              value: p?.ratio ?? 0,
              label: status,
              trailing: p?.total != null
                  ? '${formatBytes(p!.done)} / ${formatBytes(p.total)}'
                  : null,
            )
          else
            Text(status, style: text.bodySmall?.copyWith(color: color)),
        ],
      ),
    );
  }
}

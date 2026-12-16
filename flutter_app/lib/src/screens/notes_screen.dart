library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../theme.dart';
import '../vault.dart';
import '../widgets/ui.dart';
import 'note_edit_screen.dart';

class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final _query = TextEditingController();

  bool _selecting = false;
  final Set<String> _selected = {};
  String? _error;

  // 長押ししたまま指を滑らせると、通ったメモをまとめて選ぶ（動画の一覧・写真アプリと同じ）。
  // 選んでいないメモから始めたら足し、選んだメモから始めたら外す
  final _list = ScrollController();
  final _listKey = GlobalKey();
  final Map<String, GlobalKey> _cardKeys = {};
  int? _dragAnchor;
  Set<String> _dragBase = {};
  bool _dragAdds = true;
  Offset? _dragPos;
  List<Note> _dragNotes = const [];
  Timer? _autoScroll;

  GlobalKey _cardKey(String id) => _cardKeys.putIfAbsent(id, GlobalKey.new);

  int? _indexAt(Offset global) {
    for (var i = 0; i < _dragNotes.length; i++) {
      final box = _cardKeys[_dragNotes[i].id]?.currentContext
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
    final range = {for (var i = lo; i <= hi; i++) _dragNotes[i].id};
    _selected
      ..clear()
      ..addAll(
        _dragAdds ? _dragBase.union(range) : _dragBase.difference(range),
      );
  }

  void _dragStart(List<Note> notes, int index, Offset pos) {
    _dragNotes = notes;
    _dragPos = pos;
    setState(() {
      _selecting = true;
      _dragBase = {..._selected};
      _dragAdds = !_selected.contains(notes[index].id);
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

  void _startSelecting([Note? first]) {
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

  void _toggle(Note note) {
    setState(() {
      if (!_selected.remove(note.id)) _selected.add(note.id);
    });
  }

  Future<void> _deleteSelected() async {
    final data = DataScope.of(context);
    final chosen = data.notes.where((n) => _selected.contains(n.id)).toList();
    if (chosen.isEmpty) return;
    final what = chosen.length == 1
        ? '「${chosen.first.title.isEmpty ? '無題のメモ' : chosen.first.title}」'
        : '選んだ ${chosen.length} 件のメモ';
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('メモを削除'),
        content: Text('$whatを削除します。元に戻せません。'),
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
    if (yes != true || !mounted) return;
    try {
      for (final n in chosen) {
        await data.removeNote(n.id);
      }
      if (mounted) _stopSelecting();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _list.dispose();
    _autoScroll?.cancel();
    super.dispose();
  }

  bool _opening = false;

  // 素早く 2 回押しても、編集画面が 2 枚重ならないようにする
  Future<void> _open(Note note) async {
    if (_opening) return;
    _opening = true;
    try {
      await Navigator.of(context)
          .push(KagiRoute(builder: (_) => NoteEditScreen(note: note)));
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = DataScope.of(context);
    if (data.loading) return const KagiLoading(label: '復号しています…');

    final filtered = Vault.search(data.notes, _query.text);

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(space(5), space(2), space(5), 0),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'メモ',
                          style: Theme.of(context).textTheme.displayLarge,
                        ),
                        Text(
                          '${data.notes.length} 件 · 端末の中で暗号化',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (_selecting)
                    TextButton(
                      onPressed: () => setState(() {
                        final ids = filtered.map((n) => n.id).toSet();
                        if (ids.isNotEmpty && _selected.containsAll(ids)) {
                          _selected.clear();
                        } else {
                          _selected.addAll(ids);
                        }
                      }),
                      child: Text(
                        filtered.isNotEmpty &&
                                _selected.containsAll(filtered.map((n) => n.id))
                            ? '選択解除'
                            : 'すべて選択',
                      ),
                    ),
                  if (data.notes.isNotEmpty)
                    TextButton(
                      onPressed: _selecting ? _stopSelecting : _startSelecting,
                      child: Text(_selecting ? '完了' : '選択'),
                    ),
                  if (!_selecting) _AddButton(onTap: () => _open(Note())),
                ],
              ),
              SizedBox(height: space(4)),
              if (data.offline)
                const KagiBanner(
                  'サーバーに繋がらないため、前回取得した内容を表示しています。',
                  kind: BannerKind.warn,
                ),
              KagiBanner(_error ?? data.error, kind: BannerKind.error),
              if (data.notes.length > 3)
                KagiField(
                  hint: 'メモを検索',
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: data.reload,
            color: KagiColors.of(context).accent,
            backgroundColor: KagiColors.of(context).panel,
            child: filtered.isEmpty
                ? KagiCenteredScroll(
                    padding: EdgeInsets.symmetric(horizontal: space(5)),
                    child: _query.text.isNotEmpty
                        ? KagiEmpty(
                            color: KagiHues.notes,
                            icon: Icons.search,
                            title: '見つかりません',
                            note: '「${_query.text}」に一致するメモはありません。',
                          )
                        : const KagiEmpty(
                            color: KagiHues.notes,
                            icon: Icons.edit_note,
                            title: 'メモはまだありません',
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
                    itemCount: filtered.length,
                    itemBuilder: (_, i) => _NoteCard(
                      key: _cardKey(filtered[i].id),
                      note: filtered[i],
                      selecting: _selecting,
                      selected: _selected.contains(filtered[i].id),
                      onTap: _selecting
                          ? () => _toggle(filtered[i])
                          : () => _open(filtered[i]),
                      onLongPressStart: (d) =>
                          _dragStart(filtered, i, d.globalPosition),
                      onLongPressMove: (d) => _dragMove(d.globalPosition),
                      onLongPressEnd: _dragEnd,
                    ),
                  ),
          ),
        ),
        if (_selecting)
          KagiSelectionBar(
            count: _selected.length,
            emptyLabel: 'メモを選んでください',
            onDelete: _selected.isEmpty ? null : _deleteSelected,
          )
        else if (data.notes.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(bottom: space(2)),
            child: Text(
              '長押しで選択・そのまま指を滑らせるとまとめて選択',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: KagiHues.notes,
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: const SizedBox(
          width: 42,
          height: 42,
          child: Icon(Icons.add, color: Colors.white, size: 24),
        ),
      ),
    );
  }
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({
    super.key,
    required this.note,
    required this.onTap,
    this.onLongPressStart,
    this.onLongPressMove,
    this.onLongPressEnd,
    this.selecting = false,
    this.selected = false,
  });

  final Note note;
  final VoidCallback onTap;
  final GestureLongPressStartCallback? onLongPressStart;
  final GestureLongPressMoveUpdateCallback? onLongPressMove;
  final VoidCallback? onLongPressEnd;
  final bool selecting;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tint = tagColors[note.color % tagColors.length];
    final preview = note.body.replaceAll(RegExp(r'\s+'), ' ').trim();

    // 余白（下の隙間）も含めて指の位置を調べるので、Padding ごと包む
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: onLongPressStart,
      onLongPressMoveUpdate: onLongPressMove,
      onLongPressEnd: onLongPressEnd == null ? null : (_) => onLongPressEnd!(),
      onLongPressCancel: onLongPressEnd,
      child: Padding(
        padding: EdgeInsets.only(bottom: space(2.5)),
        child: Semantics(
          button: true,
          label: note.title.isEmpty ? '無題のメモ' : note.title,
          selected: selecting ? selected : null,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(KagiRadius.lg),
            child: Container(
              padding: EdgeInsets.all(space(4)),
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
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (selecting)
                      Padding(
                        padding: EdgeInsets.only(right: space(3)),
                        child: Center(
                          child: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            color: selected
                                ? KagiColors.of(context).accent
                                : KagiColors.of(context).textDim,
                          ),
                        ),
                      ),
                    Container(
                      width: 3,
                      margin: EdgeInsets.only(right: space(3.5)),
                      decoration: BoxDecoration(
                        color: tint,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              if (note.pinned)
                                Padding(
                                  padding: EdgeInsets.only(right: space(1.5)),
                                  child: const Text(
                                    '📌',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  note.title.isEmpty ? '（無題）' : note.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                              ),
                            ],
                          ),
                          if (preview.isNotEmpty) ...[
                            SizedBox(height: space(1)),
                            Text(
                              preview,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ],
                          SizedBox(height: space(2)),
                          Text(
                            relativeTime(note.updatedAt),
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
        ),
      ),
    );
  }
}

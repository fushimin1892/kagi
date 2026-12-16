library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../theme.dart';
import '../vault.dart';
import '../widgets/ui.dart';
import 'event_edit_screen.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  late DateTime _cursor = DateTime(DateTime.now().year, DateTime.now().month);
  late String _selected = dateKey(DateTime.now());

  void _shiftMonth(int delta) {
    setState(() => _cursor = DateTime(_cursor.year, _cursor.month + delta));
  }

  void _jumpToday() {
    final now = DateTime.now();
    setState(() {
      _cursor = DateTime(now.year, now.month);
      _selected = dateKey(now);
    });
  }

  bool _opening = false;

  // 素早く 2 回押しても、編集画面が 2 枚重ならないようにする
  Future<void> _open(Event event) async {
    if (_opening) return;
    _opening = true;
    try {
      await Navigator.of(context)
          .push(KagiRoute(builder: (_) => EventEditScreen(event: event)));
    } finally {
      _opening = false;
    }
  }

  List<({String key, int day, int weekday, bool inMonth})> _grid() {
    final first = DateTime(_cursor.year, _cursor.month, 1);
    final offset = first.weekday % 7;
    return List.generate(42, (i) {
      final d = DateTime(_cursor.year, _cursor.month, 1 - offset + i);
      return (
        key: dateKey(d),
        day: d.day,
        weekday: d.weekday % 7,
        inMonth: d.month == _cursor.month,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = DataScope.of(context);
    if (data.loading) return const KagiLoading(label: '復号しています…');

    final todayKey = dateKey(DateTime.now());
    final dayEvents = data.eventsByDate[_selected] ?? const <Event>[];

    return ListView(
      padding: EdgeInsets.fromLTRB(space(5), space(2), space(5), space(8)),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    monthLabel(_cursor.year, _cursor.month),
                    style: Theme.of(context).textTheme.displayLarge,
                  ),
                  InkWell(
                    onTap: _jumpToday,
                    child: Text(
                      '今日へ戻る',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: KagiColors.of(context).accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _RoundButton(
              icon: Icons.chevron_left,
              label: '前の月',
              onTap: () => _shiftMonth(-1),
            ),
            _RoundButton(
              icon: Icons.chevron_right,
              label: '次の月',
              onTap: () => _shiftMonth(1),
            ),
          ],
        ),
        SizedBox(height: space(4)),
        if (data.offline)
          const KagiBanner('オフラインのため、前回取得した内容を表示しています。', kind: BannerKind.warn),
        KagiBanner(data.error, kind: BannerKind.error),
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: space(1.5)),
                  child: Text(
                    weekdayNames[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: i == 0
                          ? const Color(0xFFFF8F8F)
                          : (i == 6
                                ? const Color(0xFF8FB8FF)
                                : KagiColors.of(context).textDim),
                    ),
                  ),
                ),
              ),
          ],
        ),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          // マスを少し低くして、下の予定欄が小さい画面でも見えるようにする
          childAspectRatio: 1.12,
          children: _grid().map((cell) {
            final events = data.eventsByDate[cell.key] ?? const <Event>[];
            final isSelected = cell.key == _selected;
            final isToday = cell.key == todayKey;
            return InkWell(
              onTap: () => setState(() => _selected = cell.key),
              borderRadius: BorderRadius.circular(KagiRadius.sm),
              child: Container(
                margin: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: isSelected
                      ? KagiColors.of(context).accent
                      : Colors.transparent,
                  border: Border.all(
                    color: isToday && !isSelected
                        ? KagiColors.of(context).accent
                        : Colors.transparent,
                  ),
                  borderRadius: BorderRadius.circular(KagiRadius.sm),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // 文字を大きくする設定でも、マスに入りきらないときだけ縮めて収める
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${cell.day}',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w400,
                            color: isSelected
                                ? Colors.white
                                : !cell.inMonth
                                ? KagiColors.of(context).textFaint
                                      .withValues(alpha: 0.5)
                                : cell.weekday == 0
                                ? const Color(0xFFFF8F8F)
                                : cell.weekday == 6
                                ? const Color(0xFF8FB8FF)
                                : KagiColors.of(context).text,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 5,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: events.take(3).map((e) {
                          return Container(
                            width: 4,
                            height: 4,
                            margin: const EdgeInsets.symmetric(horizontal: 1),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: tagColors[e.color % tagColors.length],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        SizedBox(height: space(5)),
        Row(
          children: [
            Expanded(
              child: Text(
                japaneseDateFull(_selected),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            // 見た目は直径 36 のまま、押せる所は 48×48
            Semantics(
              button: true,
              label: 'この日に予定を追加',
              excludeSemantics: true,
              onTap: () => _open(Event(date: _selected)),
              child: InkWell(
                onTap: () => _open(Event(date: _selected)),
                customBorder: const CircleBorder(),
                child: const SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Material(
                      color: KagiHues.calendar,
                      shape: CircleBorder(),
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(Icons.add, color: Colors.white, size: 21),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: space(3)),
        if (dayEvents.isEmpty)
          // メモの画面と同じ形の、空のときの案内（丸いアイコン・見出し・説明）
          KagiEmpty(
            color: KagiHues.calendar,
            icon: Icons.event_available_outlined,
            title: '予定はありません',
            gap: space(3),
          )
        else
          ...dayEvents.map((e) => _EventCard(event: e, onTap: () => _open(e))),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  // 見た目は直径 38 のまま、押せる所は 48×48（2 つの間の隙間は、広げた所で埋める）
  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Material(
              color: KagiColors.of(context).panel,
              shape: CircleBorder(
                side: BorderSide(color: KagiColors.of(context).line),
              ),
              child: SizedBox(
                width: 38,
                height: 38,
                child: Icon(icon, color: KagiColors.of(context).text, size: 20),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EventCard extends StatelessWidget {
  const _EventCard({required this.event, required this.onTap});

  final Event event;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tint = tagColors[event.color % tagColors.length];
    final time = event.allDay
        ? '終日'
        : '${clockLabel(event.startMin)}'
              '${event.endMin != null ? ' – ${clockLabel(event.endMin)}' : ''}';

    return Padding(
      padding: EdgeInsets.only(bottom: space(2.5)),
      child: Semantics(
        button: true,
        label: event.title.isEmpty ? '無題の予定' : event.title,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(KagiRadius.md),
          child: Container(
            padding: EdgeInsets.all(space(4)),
            decoration: BoxDecoration(
              color: KagiColors.of(context).panel,
              border: Border.all(color: KagiColors.of(context).line),
              borderRadius: BorderRadius.circular(KagiRadius.md),
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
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
                        Text(
                          event.title.isEmpty ? '（無題）' : event.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          time,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        if (event.memo.isNotEmpty) ...[
                          SizedBox(height: space(1)),
                          Text(
                            event.memo,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

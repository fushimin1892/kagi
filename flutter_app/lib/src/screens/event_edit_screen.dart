library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../theme.dart';
import '../vault.dart';
import '../widgets/ui.dart';

class EventEditScreen extends StatefulWidget {
  const EventEditScreen({super.key, required this.event});

  final Event event;

  @override
  State<EventEditScreen> createState() => _EventEditScreenState();
}

class _EventEditScreenState extends State<EventEditScreen> {
  late final TextEditingController _title = TextEditingController(
    text: widget.event.title,
  );
  late final TextEditingController _memo = TextEditingController(
    text: widget.event.memo,
  );
  late final TextEditingController _start = TextEditingController(
    text: clockLabel(widget.event.startMin),
  );
  late final TextEditingController _end = TextEditingController(
    text: clockLabel(widget.event.endMin),
  );

  late String _date = widget.event.date.isEmpty
      ? dateKey(DateTime.now())
      : widget.event.date;
  late bool _allDay = widget.event.allDay;
  late int _color = widget.event.color;

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _memo.dispose();
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _shiftDay(int delta) {
    final d = parseDateKey(_date).add(Duration(days: delta));
    setState(() => _date = dateKey(d));
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) {
      setState(() => _error = '予定のタイトルを入力してください。');
      return;
    }
    int? startMin;
    int? endMin;
    if (!_allDay) {
      startMin = parseClock(_start.text);
      if (startMin == null) {
        setState(() => _error = '開始時刻は 9:30 のような形式で入力してください。');
        return;
      }
      if (_end.text.trim().isNotEmpty) {
        endMin = parseClock(_end.text);
        if (endMin == null) {
          setState(() => _error = '終了時刻は 9:30 のような形式で入力してください。');
          return;
        }
        if (endMin < startMin) {
          setState(() => _error = '終了時刻が開始時刻より前になっています。');
          return;
        }
      }
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final event = widget.event.copy()
        ..title = _title.text
        ..date = _date
        ..allDay = _allDay
        ..startMin = startMin
        ..endMin = endMin
        ..memo = _memo.text
        ..color = _color;
      await DataScope.of(context).saveEvent(event);
      if (mounted) Navigator.of(context).pop();
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _busy = false;
        });
      }
    }
  }

  Future<void> _confirmDelete() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('予定を削除'),
        content: const Text('この予定を削除します。元に戻せません。'),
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
      await DataScope.of(context).removeEvent(widget.event.id);
      if (mounted) Navigator.of(context).pop();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.event.isNew;

    return KagiScreen(
      children: [
        KagiTopBar(
          onBack: () => Navigator.of(context).pop(),
          title: isNew ? '新しい予定' : '予定',
          trailing: isNew
              ? null
              : TextButton(
                  onPressed: _confirmDelete,
                  child: Text(
                    '削除',
                    style: TextStyle(
                      color: KagiColors.of(context).danger,
                      fontSize: 14,
                    ),
                  ),
                ),
        ),
        KagiBanner(_error, kind: BannerKind.error),
        KagiField(
          label: 'タイトル',
          hint: '予定の名前',
          controller: _title,
          maxLength: 120,
        ),
        const KagiSectionLabel('日付'),
        Container(
          margin: EdgeInsets.only(bottom: space(4)),
          padding: EdgeInsets.all(space(2)),
          decoration: BoxDecoration(
            color: KagiColors.of(context).panel,
            border: Border.all(color: KagiColors.of(context).line),
            borderRadius: BorderRadius.circular(KagiRadius.md),
          ),
          child: Row(
            children: [
              _SquareButton(
                icon: Icons.chevron_left,
                onTap: () => _shiftDay(-1),
              ),
              Expanded(
                child: Text(
                  japaneseDateFull(_date),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              _SquareButton(
                icon: Icons.chevron_right,
                onTap: () => _shiftDay(1),
              ),
            ],
          ),
        ),
        _AllDayRow(
          value: _allDay,
          onChanged: (v) => setState(() => _allDay = v),
        ),
        if (!_allDay)
          Padding(
            padding: EdgeInsets.only(top: space(4)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: KagiField(
                    label: '開始',
                    hint: '9:30',
                    controller: _start,
                    keyboardType: TextInputType.datetime,
                  ),
                ),
                SizedBox(width: space(4)),
                Expanded(
                  child: KagiField(
                    label: '終了（任意）',
                    hint: '10:30',
                    controller: _end,
                    keyboardType: TextInputType.datetime,
                  ),
                ),
              ],
            ),
          ),
        const KagiSectionLabel('メモ'),
        Container(
          constraints: const BoxConstraints(minHeight: 110),
          margin: EdgeInsets.only(bottom: space(4)),
          padding: EdgeInsets.all(space(4)),
          decoration: BoxDecoration(
            color: KagiColors.of(context).panel,
            border: Border.all(color: KagiColors.of(context).line),
            borderRadius: BorderRadius.circular(KagiRadius.md),
          ),
          child: TextField(
            // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
            enableIMEPersonalizedLearning: false,
            controller: _memo,
            maxLines: null,
            minLines: 4,
            style: TextStyle(
              fontSize: 15,
              height: 1.45,
              color: KagiColors.of(context).text,
            ),
            decoration: const InputDecoration(
              hintText: '持ち物、場所、連絡先など',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ),
        const KagiSectionLabel('色'),
        KagiColorPicker(
          value: _color,
          onChanged: (i) => setState(() => _color = i),
        ),
        SizedBox(height: space(5)),
        KagiButton(label: '保存', onPressed: _save, busy: _busy),
      ],
    );
  }
}

class _SquareButton extends StatelessWidget {
  const _SquareButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: KagiColors.of(context).panel2,
      borderRadius: BorderRadius.circular(KagiRadius.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KagiRadius.sm),
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, color: KagiColors.of(context).text, size: 20),
        ),
      ),
    );
  }
}

class _AllDayRow extends StatelessWidget {
  const _AllDayRow({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(KagiRadius.md),
      child: Container(
        padding: EdgeInsets.all(space(4)),
        decoration: BoxDecoration(
          color: KagiColors.of(context).panel,
          border: Border.all(color: KagiColors.of(context).line),
          borderRadius: BorderRadius.circular(KagiRadius.md),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text('終日', style: Theme.of(context).textTheme.bodyLarge),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
              activeThumbColor: Colors.white,
              activeTrackColor: KagiColors.of(context).accent,
              inactiveTrackColor: KagiColors.of(context).panel2,
            ),
          ],
        ),
      ),
    );
  }
}

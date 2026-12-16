library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../secret_chat.dart';
import '../session.dart';
import '../theme.dart';
import '../vault.dart';
import '../widgets/ui.dart';
import 'secret_screens.dart';

class NoteEditScreen extends StatefulWidget {
  const NoteEditScreen({super.key, required this.note});

  final Note note;

  @override
  State<NoteEditScreen> createState() => _NoteEditScreenState();
}

class _NoteEditScreenState extends State<NoteEditScreen> {
  late final TextEditingController _title = TextEditingController(
    text: widget.note.title,
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.note.body,
  );
  late int _color = widget.note.color;
  late bool _pinned = widget.note.pinned;

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  bool get _dirty =>
      _title.text != widget.note.title ||
      _body.text != widget.note.body ||
      _color != widget.note.color ||
      _pinned != widget.note.pinned;

  Future<void> _save() async {
    if (_title.text.trim().isEmpty && _body.text.trim().isEmpty) {
      setState(() => _error = 'タイトルか本文を入力してください。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // 「＋」で開いた新しいメモで、タイトルは空・本文は合言葉だけ・決めた色、のときだけ
    // メモには保存せず隠しページを開く
    final session = SessionScope.of(context);
    final dek = session.dek;
    final userId = session.user?.id;
    if (widget.note.isNew &&
        _title.text.trim().isEmpty &&
        dek != null &&
        userId != null &&
        await SecretPhrase.matches(_body.text, _color)) {
      if (mounted) {
        Navigator.of(
          context,
        ).pushReplacement(KagiRoute(builder: (_) => const SecretHomeScreen()));
      }
      return;
    }
    if (!mounted) return;
    try {
      final note = widget.note.copy()
        ..title = _title.text
        ..body = _body.text
        ..color = _color
        ..pinned = _pinned;
      await DataScope.of(context).saveNote(note);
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
        title: const Text('メモを削除'),
        content: const Text('このメモを削除します。元に戻せません。'),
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
      await DataScope.of(context).removeNote(widget.note.id);
      if (mounted) Navigator.of(context).pop();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  Future<void> _leave() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('保存しませんか？'),
        content: const Text('編集中の内容が失われます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('編集を続ける'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              '破棄する',
              style: TextStyle(color: KagiColors.of(context).danger),
            ),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.note.isNew;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: KagiScreen(
        children: [
          KagiTopBar(
            onBack: _leave,
            title: isNew ? '新しいメモ' : 'メモ',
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
          TextField(
            // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
            enableIMEPersonalizedLearning: false,
            controller: _title,
            maxLength: 120,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: KagiColors.of(context).text,
            ),
            decoration: const InputDecoration(
              hintText: 'タイトル',
              counterText: '',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: space(2)),
          Container(
            constraints: const BoxConstraints(minHeight: 220),
            decoration: BoxDecoration(
              color: KagiColors.of(context).panel,
              border: Border.all(color: KagiColors.of(context).line),
              borderRadius: BorderRadius.circular(KagiRadius.md),
            ),
            padding: EdgeInsets.all(space(4)),
            child: TextField(
              // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
              enableIMEPersonalizedLearning: false,
              controller: _body,
              maxLines: null,
              minLines: 8,
              style: TextStyle(
                fontSize: 16,
                height: 1.5,
                color: KagiColors.of(context).text,
              ),
              decoration: const InputDecoration(
                hintText: 'ここに本文を書きます。\nサーバーには暗号文しか届きません。',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          SizedBox(height: space(4)),
          const KagiSectionLabel('色'),
          KagiColorPicker(
            value: _color,
            onChanged: (v) => setState(() => _color = v),
          ),
          SizedBox(height: space(5)),
          _ToggleRow(
            icon: _pinned ? '📌' : '📍',
            label: '先頭に固定する',
            value: _pinned,
            onChanged: (v) => setState(() => _pinned = v),
          ),
          SizedBox(height: space(6)),
          KagiButton(label: '保存', onPressed: _save, busy: _busy),
          if (!isNew) ...[
            SizedBox(height: space(4)),
            Text(
              '最終更新 ${relativeTime(widget.note.updatedAt)}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.onChanged,
    this.icon,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? icon;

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
            if (icon != null)
              Padding(
                padding: EdgeInsets.only(right: space(3)),
                child: Text(icon!, style: const TextStyle(fontSize: 16)),
              ),
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.bodyLarge),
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

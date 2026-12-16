library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../local_prefs.dart';
import '../theme.dart';
import 'ui.dart';
import '../lock_guard.dart';

/// 設定画面のアイコン。この端末だけに保存し、サーバーには送らない
class AvatarChoice {
  const AvatarChoice({this.color = 0, this.icon, this.photo});

  final int color;
  final String? icon;
  final Uint8List? photo;

  static const _photoLimit = 400 * 1024;

  /// 動く GIF は縮めると 1 枚の絵になるので、そのまま置く。端末の保存場所を圧迫しないよう 1MB まで
  static const _gifLimit = 1024 * 1024;

  static String _key(String email) => 'kagi.avatar.${email.toLowerCase()}';

  static Future<AvatarChoice> load(String email) async {
    try {
      final raw = await readLocalPref(_key(email));
      if (raw == null) return const AvatarChoice();
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final p = m['p'] as String?;
      return AvatarChoice(
        color: ((m['c'] as num?)?.toInt() ?? 0).clamp(0, avatarColors.length),
        icon: avatarIcons.containsKey(m['i']) ? m['i'] as String : null,
        photo: p == null ? null : base64Decode(p),
      );
    } catch (_) {
      return const AvatarChoice();
    }
  }

  Future<void> save(String email) => writeLocalPref(
    _key(email),
    jsonEncode({
      'c': color,
      if (icon != null) 'i': icon,
      if (photo != null) 'p': base64Encode(photo!),
    }),
  );

  AvatarChoice withColor(int c) => AvatarChoice(color: c, icon: icon);
  AvatarChoice withIcon(String? i) => AvatarChoice(color: color, icon: i);
  AvatarChoice withPhoto(Uint8List p) =>
      AvatarChoice(color: color, icon: icon, photo: p);
  AvatarChoice withoutPhoto() => AvatarChoice(color: color, icon: icon);
}

/// 0 番はテーマの色（accent → violet）
const avatarColors = <List<Color>?>[
  null,
  [Color(0xFFFF8A65), Color(0xFFFF5E8A)],
  [Color(0xFFFBBF24), Color(0xFFF97316)],
  [Color(0xFFF472B6), Color(0xFFA78BFA)],
  [Color(0xFF34D399), Color(0xFF0EA5E9)],
  [Color(0xFF4ADE80), Color(0xFF16A34A)],
  [Color(0xFF22D3EE), Color(0xFF6366F1)],
  [Color(0xFF94A3B8), Color(0xFF334155)],
];

const avatarIcons = <String, IconData>{
  'pets': Icons.pets_rounded,
  'favorite': Icons.favorite_rounded,
  'star': Icons.star_rounded,
  'flower': Icons.local_florist_rounded,
  'sun': Icons.wb_sunny_rounded,
  'moon': Icons.nightlight_round,
  'music': Icons.music_note_rounded,
  'game': Icons.sports_esports_rounded,
  'coffee': Icons.coffee_rounded,
  'cake': Icons.cake_rounded,
  'flight': Icons.flight_rounded,
  'bike': Icons.directions_bike_rounded,
  'camera': Icons.camera_alt_rounded,
  'rocket': Icons.rocket_launch_rounded,
  'leaf': Icons.eco_rounded,
  'snow': Icons.ac_unit_rounded,
  'bolt': Icons.bolt_rounded,
  'palette': Icons.palette_rounded,
  'soccer': Icons.sports_soccer_rounded,
  'face': Icons.face_rounded,
};

List<Color> _gradient(BuildContext context, int index) {
  final c = KagiColors.of(context);
  final picked = index > 0 && index < avatarColors.length
      ? avatarColors[index]
      : null;
  return picked ?? [c.accent, c.violet];
}

class KagiAvatar extends StatelessWidget {
  const KagiAvatar({
    super.key,
    required this.choice,
    required this.initial,
    this.size = 48,
  });

  final AvatarChoice choice;
  final String initial;
  final double size;

  @override
  Widget build(BuildContext context) {
    final photo = choice.photo;
    if (photo != null) {
      return ClipOval(
        child: Image.memory(
          photo,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _plain(context),
        ),
      );
    }
    return _plain(context);
  }

  Widget _plain(BuildContext context) {
    final icon = avatarIcons[choice.icon];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: _gradient(context, choice.color),
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: icon != null
          ? Icon(icon, color: Colors.white, size: size * 0.52)
          : Text(
              initial,
              style: TextStyle(
                color: Colors.white,
                fontSize: size * 0.42,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
  }
}

/// アイコンを選ぶシート。選ぶたびに onChanged で保存する
Future<void> showAvatarEditor(
  BuildContext context, {
  required AvatarChoice current,
  required String initial,
  required ValueChanged<AvatarChoice> onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: KagiColors.of(context).panel,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) =>
        _AvatarEditor(initial: current, letter: initial, onChanged: onChanged),
  );
}

class _AvatarEditor extends StatefulWidget {
  const _AvatarEditor({
    required this.initial,
    required this.letter,
    required this.onChanged,
  });

  final AvatarChoice initial;
  final String letter;
  final ValueChanged<AvatarChoice> onChanged;

  @override
  State<_AvatarEditor> createState() => _AvatarEditorState();
}

class _AvatarEditorState extends State<_AvatarEditor> {
  late AvatarChoice _choice = widget.initial;
  bool _picking = false;
  String? _error;

  void _set(AvatarChoice next) {
    setState(() {
      _choice = next;
      _error = null;
    });
    widget.onChanged(next);
  }

  Future<void> _pickPhoto() async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      // 縮める設定を付けると GIF が 1 枚の絵になってしまうので、元のまま受け取ってからここで縮める
      final picked = await LockGuard.during(
        () => ImagePicker().pickImage(
          source: ImageSource.gallery,
          requestFullMetadata: false,
        ),
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (_isGif(bytes)) {
        if (bytes.length > AvatarChoice._gifLimit) {
          if (mounted) {
            setState(() => _error = 'GIF が大きすぎます（1MB まで）。短いものか小さいものを選んでください。');
          }
          return;
        }
        if (mounted) _set(_choice.withPhoto(bytes));
        return;
      }
      final small = await _shrink(bytes);
      if (small.length > AvatarChoice._photoLimit) {
        if (mounted) setState(() => _error = '写真が大きすぎます。別の写真を選んでください。');
        return;
      }
      if (mounted) _set(_choice.withPhoto(small));
    } catch (_) {
      if (mounted) setState(() => _error = '写真を読み込めませんでした。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    final hasPhoto = _choice.photo != null;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(space(5), space(3), space(5), space(5)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              SizedBox(height: space(4)),
              Row(
                children: [
                  KagiAvatar(choice: _choice, initial: widget.letter, size: 72),
                  SizedBox(width: space(4)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('アイコン', style: text.titleMedium),
                        SizedBox(height: space(1)),
                        Text('この端末だけに保存されます', style: text.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: space(4)),
              Row(
                children: [
                  Expanded(
                    child: KagiButton(
                      label: hasPhoto ? '写真・GIF を変える' : '写真・GIF から選ぶ',
                      variant: KagiButtonVariant.ghost,
                      busy: _picking,
                      onPressed: _picking ? null : _pickPhoto,
                    ),
                  ),
                  if (hasPhoto) ...[
                    SizedBox(width: space(3)),
                    Expanded(
                      child: KagiButton(
                        label: '写真をやめる',
                        variant: KagiButtonVariant.quiet,
                        onPressed: () => _set(_choice.withoutPhoto()),
                      ),
                    ),
                  ],
                ],
              ),
              if (_error != null) ...[
                SizedBox(height: space(2)),
                KagiBanner(_error, kind: BannerKind.error),
              ],
              SizedBox(height: space(5)),
              const KagiSectionLabel('色'),
              Wrap(
                spacing: space(3),
                runSpacing: space(3),
                children: [
                  for (var i = 0; i < avatarColors.length; i++)
                    _Pick(
                      selected: !hasPhoto && _choice.color == i,
                      label: '色 ${i + 1}',
                      onTap: () => _set(_choice.withColor(i)),
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: _gradient(context, i),
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              SizedBox(height: space(5)),
              const KagiSectionLabel('絵柄'),
              Wrap(
                spacing: space(3),
                runSpacing: space(3),
                children: [
                  _Pick(
                    selected: !hasPhoto && _choice.icon == null,
                    label: '頭文字',
                    onTap: () => _set(_choice.withIcon(null)),
                    child: _IconFace(
                      color: _choice.color,
                      child: Text(
                        widget.letter,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  for (final e in avatarIcons.entries)
                    _Pick(
                      selected: !hasPhoto && _choice.icon == e.key,
                      label: e.key,
                      onTap: () => _set(_choice.withIcon(e.key)),
                      child: _IconFace(
                        color: _choice.color,
                        child: Icon(e.value, color: Colors.white, size: 22),
                      ),
                    ),
                ],
              ),
              if (hasPhoto) ...[
                SizedBox(height: space(3)),
                Text('色や絵柄を選ぶと、写真はやめて切り替わります。', style: text.bodySmall),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

bool _isGif(Uint8List b) =>
    b.length > 6 &&
    b[0] == 0x47 &&
    b[1] == 0x49 &&
    b[2] == 0x46 &&
    b[3] == 0x38;

/// 長い辺を 320px に縮めて PNG にする（撮影場所などの情報も一緒に落ちる）
Future<Uint8List> _shrink(Uint8List bytes) async {
  const side = 320;
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (w, h) {
      if (w <= side && h <= side) {
        return ui.TargetImageSize(width: w, height: h);
      }
      return w >= h
          ? ui.TargetImageSize(width: side)
          : ui.TargetImageSize(height: side);
    },
  );
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  if (data == null) throw StateError('写真を変換できませんでした');
  return data.buffer.asUint8List();
}

class _IconFace extends StatelessWidget {
  const _IconFace({required this.color, required this.child});

  final int color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(
        colors: _gradient(context, color),
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    child: child,
  );
}

class _Pick extends StatelessWidget {
  const _Pick({
    required this.selected,
    required this.label,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 48,
          height: 48,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? c.accent : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

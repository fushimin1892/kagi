library;

import 'package:flutter/material.dart';

import '../theme.dart';

/// 新しく決める PIN は 6〜8 桁（4 桁は総当たりに弱いため）
const int pinMin = 6;
const int pinMax = 8;

/// 以前に決めた 4〜5 桁の PIN でも、一度は開けるようにする（開いたら決め直してもらう）
const int pinMinLegacy = 4;

// 管理画面（server/public/admin.html）の PIN 画面と同じ寸法・色にそろえる

/// PIN の画面の字体。アプリの標準の字体には太字が無く、管理画面より細く小さく見えるので、
/// Noto Sans JP の各太さから PIN の画面で使う文字だけを切り出したものを使う（pubspec.yaml の fonts）
const String pinFont = 'KagiPin';
const double _keyGap = 12;
const double _keyHeight = 64;
const double _padMaxWidth = 300;

/// 管理画面の --grad と同じ、決定のキーの色
LinearGradient pinGradient(BuildContext context) {
  final light = Theme.of(context).brightness == Brightness.light;
  return LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: light
        ? const [Color(0xFF245BC4), Color(0xFF5B3FC0)]
        : const [Color(0xFF3E6FE0), Color(0xFF6A4FD8)],
  );
}

class PinDots extends StatelessWidget {
  const PinDots({
    super.key,
    required this.filled,
    this.minCount = pinMin,
    this.error = false,
  });

  final int filled;
  final int minCount;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final count = filled > minCount ? filled : minCount;
    return Semantics(
      label: 'PIN $filled 桁入力済み',
      excludeSemantics: true,
      child: Padding(
        // 管理画面: margin 18px 0 8px、丸 14px、間 14px、枠 2px
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: SizedBox(
          height: 16,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < count; i++) ...[
                if (i > 0) const SizedBox(width: 14),
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < filled
                        ? (error ? c.danger : c.accent)
                        : Colors.transparent,
                    border: Border.all(
                      color: error
                          ? c.danger
                          : (i < filled ? c.accent : c.textFaint),
                      width: 2,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 数字のキー（管理画面の PIN と同じ見た目）。
/// [submitLabel] を渡すと、右下が決定のキー、左下が 1 文字消すキーになる
class PinPad extends StatelessWidget {
  const PinPad({
    super.key,
    required this.value,
    required this.onChanged,
    this.onFilled,
    this.disabled = false,
    this.submitLabel,
    this.onSubmit,
    this.minLength = pinMin,
  });

  /// 決定のキーが押せるようになる桁数
  final int minLength;

  final String value;
  final ValueChanged<String> onChanged;

  final ValueChanged<String>? onFilled;
  final bool disabled;
  final String? submitLabel;
  final VoidCallback? onSubmit;

  bool get _canSubmit =>
      !disabled && value.length >= minLength && onSubmit != null;

  void _press(String key) {
    if (disabled) return;
    if (key == 'ok') {
      if (_canSubmit) onSubmit!();
      return;
    }
    if (key == 'back') {
      if (value.isNotEmpty) onChanged(value.substring(0, value.length - 1));
      return;
    }
    if (key == 'clear') {
      onChanged('');
      return;
    }
    if (value.length >= pinMax) return;
    final next = value + key;
    onChanged(next);
    if (next.length == pinMax) onFilled?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      if (submitLabel != null) ['back', '0', 'ok'] else ['clear', '0', 'back'],
    ];
    final radius = BorderRadius.circular(KagiRadius.lg);

    // ⌫ は文字だと端末の字体によって □ に化けるので、同じ形のアイコンで描く
    Widget face(String key) => switch (key) {
      // 管理画面の ⌫ のキー（同じ図形の SVG）と同じ線の形・同じ色
      'back' => Icon(Icons.backspace_outlined, size: 24, color: c.text),
      'ok' => Text(
        submitLabel!,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontFamily: pinFont,
          fontSize: 16,
          fontWeight: FontWeight.w800,
          color: Colors.white,
        ),
      ),
      'clear' => Text(
        'クリア',
        style: TextStyle(fontFamily: pinFont, fontSize: 14, color: c.textDim),
      ),
      _ => Text(
        key,
        style: TextStyle(
          fontFamily: pinFont,
          fontSize: 24,
          fontWeight: FontWeight.w800,
          color: c.text,
        ),
      ),
    };

    Widget keyButton(String key) {
      final isOk = key == 'ok';
      final enabled = !disabled && (!isOk || _canSubmit);
      final label = switch (key) {
        'back' => '1 文字消す',
        'clear' => 'クリア',
        'ok' => submitLabel!,
        _ => key,
      };
      return Expanded(
        child: Opacity(
          opacity: enabled ? 1 : (isOk ? 0.5 : 0.4),
          child: Material(
            type: MaterialType.transparency,
            child: Ink(
              height: _keyHeight,
              decoration: BoxDecoration(
                borderRadius: radius,
                color: isOk ? null : c.panel2,
                gradient: isOk ? pinGradient(context) : null,
              ),
              child: InkWell(
                onTap: enabled ? () => _press(key) : null,
                borderRadius: radius,
                child: Semantics(
                  button: true,
                  enabled: enabled,
                  label: label,
                  excludeSemantics: true,
                  child: Center(child: face(key)),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _padMaxWidth),
        child: Column(
          children: [
            for (var r = 0; r < rows.length; r++) ...[
              if (r > 0) const SizedBox(height: _keyGap),
              Row(
                children: [
                  for (var k = 0; k < 3; k++) ...[
                    if (k > 0) const SizedBox(width: _keyGap),
                    keyButton(rows[r][k]),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// PIN の画面の上に出す、アプリのアイコンと名前（管理画面の「Kagi 管理・管理者専用」と同じ形）
class KagiBrand extends StatelessWidget {
  const KagiBrand({super.key, this.tagline = 'あなた専用'});

  final String tagline;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    return Column(
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99245BC4),
                blurRadius: 24,
                spreadRadius: -10,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Image.asset(
              'assets/brand/app-icon.png',
              width: 64,
              height: 64,
              fit: BoxFit.cover,
              semanticLabel: 'Kagi',
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 行の高さを固定して、字体の読み込みの前後で下が動かないようにする（管理画面の CSS も同じ値）
        SizedBox(
          height: 32,
          child: Center(
            child: Text(
              'Kagi',
              style: TextStyle(
                fontFamily: pinFont,
                fontSize: 24,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.2,
                color: c.text,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 20,
          child: Center(
            child: Text(
              tagline,
              style: TextStyle(
                fontFamily: pinFont,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: c.textDim,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// PIN の画面の下に置く、文字だけのリンク（管理画面の「管理者パスワードで入る」と同じ）
class PinLink extends StatelessWidget {
  const PinLink({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: KagiColors.of(context).accent,
        minimumSize: const Size(44, 40),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        textStyle: const TextStyle(
          fontFamily: pinFont,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      child: Text(label),
    );
  }
}

/// PIN の画面の形（管理画面と同じ）: 上寄せで、アイコンと名前、その下のカードに題名・説明・丸・キー・リンク。
/// 縦に収まらない小さい画面では、スクロールできる
class PinCardLayout extends StatelessWidget {
  const PinCardLayout({
    super.key,
    required this.title,
    required this.content,
    this.subtitle,
    this.error,
    this.busyText,
    this.footer = const [],
  });

  final String title;
  final String? subtitle;

  /// 間違えたときの知らせ（説明の場所に赤で出す）
  final String? error;

  /// 確かめている間の知らせ（説明の場所に出す。キーは消さない）
  final String? busyText;
  final List<Widget> content;
  final List<Widget> footer;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        // 管理画面: 上の余白 16px ＋ 画面の高さの 8%
        padding: EdgeInsets.only(
          top: 8 + MediaQuery.sizeOf(context).height * 0.08,
          bottom: 24,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const KagiBrand(),
                const SizedBox(height: 22),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: c.panel,
                    borderRadius: BorderRadius.circular(KagiRadius.lg),
                    border: Border.all(color: c.line),
                    boxShadow: [
                      BoxShadow(
                        color: c.text.withValues(alpha: 0.05),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      SizedBox(
                        height: 24,
                        child: Center(
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: pinFont,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: c.text,
                            ),
                          ),
                        ),
                      ),
                      if (subtitle != null ||
                          error != null ||
                          busyText != null) ...[
                        const SizedBox(height: 10),
                        // 間違えたときの知らせは、説明の場所に入れ替えて出す。
                        // いつも 2 行分の高さを取っておくので、知らせが出てもキーの位置は動かない
                        SizedBox(
                          height: 42,
                          child: Center(
                            child: Text(
                              error ?? busyText ?? subtitle!,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: pinFont,
                                fontSize: 13,
                                height: 1.55,
                                fontWeight: error != null
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: error != null ? c.danger : c.textDim,
                              ),
                            ),
                          ),
                        ),
                      ],
                      ...content,
                      if (footer.isNotEmpty) const SizedBox(height: 6),
                      ...footer,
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

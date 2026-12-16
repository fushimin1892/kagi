library;

import 'package:flutter/material.dart';

import '../theme.dart';
import '../theme_preference.dart';
import 'ui.dart';

/// 表示（自動 / ライト / ダーク）を、画面の見本つきのカード 3 枚から選ぶ
class AppearanceSelector extends StatefulWidget {
  const AppearanceSelector({super.key});

  @override
  State<AppearanceSelector> createState() => _AppearanceSelectorState();
}

class _AppearanceSelectorState extends State<AppearanceSelector> {
  String? _error;

  Future<void> _select(ThemeController appearance, ThemeMode mode) async {
    if (mode == appearance.mode) return;
    setState(() => _error = null);
    try {
      await appearance.setMode(mode);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '表示は切り替わりましたが、この端末に設定を保存できませんでした。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final appearance = ThemePreferenceScope.of(context);
    const options = [
      (ThemeMode.system, '自動'),
      (ThemeMode.light, 'ライト'),
      (ThemeMode.dark, 'ダーク'),
    ];
    return KagiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const KagiSectionLabel('表示'),
          Row(
            children: [
              for (final (i, (mode, label)) in options.indexed) ...[
                if (i > 0) SizedBox(width: space(3)),
                Expanded(
                  child: _ModeTile(
                    mode: mode,
                    label: label,
                    selected: appearance.mode == mode,
                    onTap: () => _select(appearance, mode),
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: space(3)),
          Text(
            appearance.mode == ThemeMode.system
                ? '端末の設定（ライト / ダーク）に合わせて切り替わります。'
                : 'この端末では常にこの表示を使います。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_error != null) ...[
            SizedBox(height: space(2)),
            KagiBanner(_error, kind: BannerKind.warn),
          ],
        ],
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.mode,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final ThemeMode mode;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    final preview = switch (mode) {
      ThemeMode.light => const _Preview(KagiColors.light),
      ThemeMode.dark => const _Preview(KagiColors.dark),
      ThemeMode.system => const _SplitPreview(),
    };
    return Semantics(
      button: true,
      selected: selected,
      label: '表示を$labelにする',
      excludeSemantics: true,
      // 中の InkWell の「押す」は excludeSemantics で隠れるので、ここで読み上げ側に渡す
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KagiRadius.md),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: space(1)),
          child: Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(KagiRadius.md),
                  border: Border.all(
                    color: selected ? c.accent : c.line,
                    width: selected ? 2 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(KagiRadius.md - 4),
                  child: AspectRatio(aspectRatio: 3 / 4, child: preview),
                ),
              ),
              SizedBox(height: space(2)),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected ? c.accent : Colors.transparent,
                      border: Border.all(
                        color: selected ? c.accent : c.textFaint,
                        width: 1.5,
                      ),
                    ),
                    child: selected
                        ? Icon(Icons.check, size: 13, color: c.panel)
                        : null,
                  ),
                  SizedBox(width: space(1.5)),
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge?.copyWith(
                        color: selected ? c.text : c.textDim,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 画面の見本（見出し・カード・ボタン）
class _Preview extends StatelessWidget {
  const _Preview(this.c);

  final KagiColors c;

  @override
  Widget build(BuildContext context) {
    Widget bar(double widthFactor, Color color, double height) =>
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: widthFactor,
          child: Container(
            height: height,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(height),
            ),
          ),
        );
    return Container(
      color: c.bg,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          bar(0.55, c.text, 5),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: c.panel,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: c.line, width: 0.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  bar(0.8, c.textDim, 3),
                  const SizedBox(height: 4),
                  bar(0.6, c.textFaint, 3),
                  const SizedBox(height: 4),
                  bar(0.7, c.textFaint, 3),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Container(
            height: 9,
            decoration: BoxDecoration(
              color: c.accent,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「自動」の見本。左上がライト、右下がダーク
class _SplitPreview extends StatelessWidget {
  const _SplitPreview();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Preview(KagiColors.light),
        ClipPath(
          clipper: _DiagonalClipper(),
          child: const _Preview(KagiColors.dark),
        ),
      ],
    );
  }
}

class _DiagonalClipper extends CustomClipper<Path> {
  @override
  Path getClip(Size size) => Path()
    ..moveTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();

  @override
  bool shouldReclip(_DiagonalClipper oldClipper) => false;
}

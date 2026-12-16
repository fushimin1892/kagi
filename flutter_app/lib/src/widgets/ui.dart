library;

import 'package:flutter/material.dart';

import '../theme.dart';

class KagiScreen extends StatelessWidget {
  const KagiScreen({
    super.key,
    required this.children,
    this.scroll = true,
    this.padded = true,
  });

  final List<Widget> children;
  final bool scroll;
  final bool padded;

  @override
  Widget build(BuildContext context) {
    final padding = EdgeInsets.fromLTRB(
      padded ? space(5) : 0,
      space(2),
      padded ? space(5) : 0,
      space(6),
    );
    final column = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
    return Scaffold(
      backgroundColor: KagiColors.of(context).bg,
      body: SafeArea(
        child: scroll
            ? SingleChildScrollView(
                padding: padding,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: column,
              )
            : Padding(padding: padding, child: column),
      ),
    );
  }
}

bool _isLight(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light;

/// カードや行を浮かせる淡い影。ライトモードだけ使う
List<BoxShadow>? kagiSoftShadow(BuildContext context) => _isLight(context)
    ? const [
        BoxShadow(
          color: Color(0x0F1B2A4A),
          blurRadius: 18,
          offset: Offset(0, 4),
        ),
      ]
    : null;

class KagiCard extends StatelessWidget {
  const KagiCard({
    super.key,
    required this.child,
    this.onTap,
    this.borderColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final body = Container(
      padding: EdgeInsets.all(space(4)),
      margin: EdgeInsets.only(bottom: space(3)),
      decoration: BoxDecoration(
        color: KagiColors.of(context).panel,
        border: Border.all(color: borderColor ?? KagiColors.of(context).line),
        borderRadius: BorderRadius.circular(KagiRadius.lg),
        boxShadow: kagiSoftShadow(context),
      ),
      child: child,
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(KagiRadius.lg),
      child: body,
    );
  }
}

class KagiTitle extends StatelessWidget {
  const KagiTitle(this.title, {super.key, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: space(6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.displayLarge),
          if (subtitle != null) ...[
            SizedBox(height: space(2)),
            Text(subtitle!, style: Theme.of(context).textTheme.bodyMedium),
          ],
        ],
      ),
    );
  }
}

enum BannerKind { info, ok, warn, error }

class KagiBanner extends StatelessWidget {
  const KagiBanner(this.message, {super.key, this.kind = BannerKind.info});

  final String? message;
  final BannerKind kind;

  @override
  Widget build(BuildContext context) {
    final text = message;
    if (text == null || text.isEmpty) return const SizedBox.shrink();

    late final Color base;
    switch (kind) {
      case BannerKind.ok:
        base = KagiColors.of(context).ok;
      case BannerKind.warn:
        base = KagiColors.of(context).warn;
      case BannerKind.error:
        base = KagiColors.of(context).danger;
      case BannerKind.info:
        base = KagiColors.of(context).accent;
    }

    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(bottom: space(4)),
      padding: EdgeInsets.symmetric(horizontal: space(3.5), vertical: space(3)),
      decoration: BoxDecoration(
        color: base.withValues(alpha: 0.12),
        border: Border.all(color: base.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(KagiRadius.md),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: _isLight(context)
              ? Color.lerp(base, Colors.black, 0.2)
              : Color.lerp(base, Colors.white, 0.45),
          fontSize: 13.5,
          height: 1.5,
        ),
      ),
    );
  }
}

class KagiField extends StatefulWidget {
  const KagiField({
    super.key,
    this.label,
    this.hint,
    this.helper,
    this.errorText,
    this.controller,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.onChanged,
    this.autofocus = false,
    this.maxLength,
    this.maxLines = 1,
  });

  final String? label;
  final String? hint;
  final String? helper;
  final String? errorText;
  final TextEditingController? controller;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final int? maxLength;

  final int maxLines;

  @override
  State<KagiField> createState() => _KagiFieldState();
}

class _KagiFieldState extends State<KagiField> {
  late bool _hidden = widget.obscure;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: space(4)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.label != null) ...[
            Text(
              widget.label!,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: KagiColors.of(context).textDim,
              ),
            ),
            SizedBox(height: space(2)),
          ],
          TextField(
            // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
            enableIMEPersonalizedLearning: false,
            controller: widget.controller,
            obscureText: _hidden,
            autofocus: widget.autofocus,
            keyboardType: widget.keyboardType,
            textInputAction: widget.textInputAction,
            onSubmitted: widget.onSubmitted,
            onChanged: widget.onChanged,
            maxLength: widget.maxLength,
            maxLines: widget.obscure ? 1 : widget.maxLines,
            minLines: widget.maxLines > 1 ? 3 : null,
            autocorrect: false,
            enableSuggestions: !widget.obscure,
            style: TextStyle(fontSize: 16, color: KagiColors.of(context).text),
            decoration: InputDecoration(
              hintText: widget.hint,
              counterText: '',
              errorText: widget.errorText,
              suffixIcon: widget.obscure
                  ? TextButton(
                      onPressed: () => setState(() => _hidden = !_hidden),
                      child: Text(
                        _hidden ? '表示' : '隠す',
                        style: TextStyle(
                          fontSize: 12,
                          color: KagiColors.of(context).textDim,
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          if (widget.errorText == null && widget.helper != null) ...[
            SizedBox(height: space(1.5)),
            Text(
              widget.helper!,
              style: TextStyle(
                fontSize: 12.5,
                color: KagiColors.of(context).textFaint,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class KagiButton extends StatelessWidget {
  const KagiButton({
    super.key,
    required this.label,
    this.onPressed,
    this.busy = false,
    this.variant = KagiButtonVariant.primary,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final KagiButtonVariant variant;
  final String? icon;

  @override
  Widget build(BuildContext context) {
    final disabled = busy || onPressed == null;
    final button = _build(context, disabled);
    return Semantics(
      button: true,
      enabled: !disabled,
      label: busy ? '$label（処理中）' : null,
      child: _PressScale(enabled: !disabled, child: button),
    );
  }

  Widget _build(BuildContext context, bool disabled) {
    final colors = KagiColors.of(context);
    final spinnerColor = switch (variant) {
      KagiButtonVariant.primary => colors.textDim,
      KagiButtonVariant.danger => colors.danger,
      _ => colors.accent,
    };
    final child = busy
        ? SizedBox(
            height: 20,
            width: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: spinnerColor,
            ),
          )
        : Text(icon == null ? label : '$icon  $label');

    switch (variant) {
      case KagiButtonVariant.primary:
        final colors = KagiColors.of(context);
        final button = FilledButton(
          onPressed: disabled ? null : onPressed,
          style: disabled
              ? null
              : FilledButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                ),
          child: child,
        );
        if (disabled) return button;
        return DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(KagiRadius.md),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                colors.accentDark,
                Color.lerp(colors.accentDark, colors.violet, 0.35)!,
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: colors.accentDark.withValues(alpha: 0.28),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: button,
        );
      case KagiButtonVariant.ghost:
        return OutlinedButton(
          onPressed: disabled ? null : onPressed,
          child: child,
        );
      case KagiButtonVariant.quiet:
        return TextButton(onPressed: disabled ? null : onPressed, child: child);
      case KagiButtonVariant.danger:
        return OutlinedButton(
          onPressed: disabled ? null : onPressed,
          style: OutlinedButton.styleFrom(
            foregroundColor: KagiColors.of(context).danger,
            side: BorderSide(
              color: KagiColors.of(context).danger.withValues(alpha: 0.4),
            ),
            backgroundColor: KagiColors.of(context).danger
                .withValues(alpha: 0.08),
          ),
          child: child,
        );
    }
  }
}

enum KagiButtonVariant { primary, ghost, quiet, danger }

class _PressScale extends StatefulWidget {
  const _PressScale({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down && mounted) setState(() => _down = down);
  }

  @override
  void didUpdateWidget(_PressScale old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) _down = false;
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!widget.enabled || still) return widget.child;
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? 0.97 : 1,
        duration: Duration(milliseconds: _down ? 70 : 140),
        curve: _down ? Curves.easeOut : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

class KagiPill extends StatelessWidget {
  const KagiPill(this.label, {super.key, this.tint});

  final String label;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: space(2.5),
        vertical: space(1.25),
      ),
      decoration: BoxDecoration(
        color: tint == null
            ? KagiColors.of(context).panel2
            : tint!.withValues(alpha: 0.12),
        border: Border.all(
          color: tint == null
              ? KagiColors.of(context).line
              : tint!.withValues(alpha: 0.4),
        ),
        borderRadius: BorderRadius.circular(KagiRadius.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: tint ?? KagiColors.of(context).textDim,
        ),
      ),
    );
  }
}

class KagiProgress extends StatelessWidget {
  const KagiProgress({
    super.key,
    required this.value,
    this.label,
    this.trailing,
  });

  final double value;
  final String? label;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(0.0, 1.0);
    return Padding(
      padding: EdgeInsets.only(top: space(3)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(KagiRadius.pill),
            child: LinearProgressIndicator(
              value: clamped,
              minHeight: 6,
              backgroundColor: KagiColors.of(context).panel2,
              valueColor: AlwaysStoppedAnimation(KagiColors.of(context).accent),
            ),
          ),
          SizedBox(height: space(2)),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label ?? '', style: Theme.of(context).textTheme.bodySmall),
              Text(
                trailing ?? '${(clamped * 100).round()}%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 画面の上に置く大きなアイコン（ログイン・PIN・メール確認など）。
/// 絵文字は端末ごとに絵柄が変わるので使わず、ボタンと同じ青のグラデーションにそろえる
class KagiBadge extends StatelessWidget {
  const KagiBadge(this.icon, {super.key, this.size = 60});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = KagiColors.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.accentDark,
            Color.lerp(colors.accentDark, colors.violet, 0.45)!,
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: colors.accentDark.withValues(alpha: 0.35),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Icon(icon, color: Colors.white, size: size * 0.48),
    );
  }
}

class KagiEmpty extends StatelessWidget {
  const KagiEmpty({
    super.key,
    required this.icon,
    required this.title,
    this.note,
    this.action,
    this.compact = false,
    this.color,
    this.gap,
  });

  /// 上下の余白（大きい形のとき）。無ければ画面いっぱいの空の案内に合う広さ
  final double? gap;

  /// アイコンの色（画面ごとの色）。無ければアクセントの色
  final Color? color;

  final IconData icon;
  final String title;
  final String? note;
  final Widget? action;

  /// 下に余白の少ない場所（カレンダーの予定欄など）では小さく出す
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final c = KagiColors.of(context);
    final tint = color ?? c.accent;
    if (compact) {
      // 狭い場所では、アイコンと文字を横に並べて 1 行にまとめる
      return Container(
        padding: EdgeInsets.all(space(4)),
        decoration: BoxDecoration(
          color: c.panel,
          borderRadius: BorderRadius.circular(KagiRadius.lg),
          border: Border.all(color: c.line),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: tint.withValues(alpha: 0.14),
              ),
              child: Icon(icon, size: 22, color: tint),
            ),
            SizedBox(width: space(3)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: text.titleMedium),
                  if (note != null) Text(note!, style: text.bodySmall),
                ],
              ),
            ),
            ?action,
          ],
        ),
      );
    }
    const size = 80.0;
    // 空の画面は目立つ場所なので、一覧の文字より一回り大きくして読みやすくする
    return Padding(
      padding: EdgeInsets.symmetric(vertical: gap ?? space(compact ? 5 : 14)),
      child: Column(
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: tint.withValues(alpha: 0.14),
              border: Border.all(color: tint.withValues(alpha: 0.24)),
            ),
            child: Icon(icon, size: size * 0.45, color: tint),
          ),
          SizedBox(height: space(compact ? 3 : 4)),
          Text(
            title,
            textAlign: TextAlign.center,
            style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (note != null) ...[
            SizedBox(height: space(2.5)),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                note!,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(fontSize: 15, height: 1.6),
              ),
            ),
          ],
          if (action != null) ...[SizedBox(height: space(5)), action!],
        ],
      ),
    );
  }
}

/// 引っ張って更新（RefreshIndicator）を使えるまま、中身を画面の上下まんなかに置く。
/// 一覧が空のときの案内（KagiEmpty）に使う。
class KagiCenteredScroll extends StatelessWidget {
  const KagiCenteredScroll({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - padding.vertical).clamp(
              0,
              double.infinity,
            ),
          ),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class KagiLoading extends StatelessWidget {
  const KagiLoading({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: space(12)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: KagiColors.of(context).accent),
            if (label != null) ...[
              SizedBox(height: space(3)),
              Text(label!, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}

class KagiTopBar extends StatelessWidget {
  const KagiTopBar({super.key, this.title, this.onBack, this.trailing});

  final String? title;
  final VoidCallback? onBack;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: space(4)),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: onBack == null
                ? null
                : Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: onBack,
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        foregroundColor: KagiColors.of(context).accent,
                      ),
                      child: Semantics(
                        label: '戻る',
                        excludeSemantics: true,
                        child: const Text(
                          '‹  戻る',
                          style: TextStyle(fontSize: 15),
                        ),
                      ),
                    ),
                  ),
          ),
          Expanded(
            child: Text(
              title ?? '',
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          SizedBox(
            width: 80,
            child: Align(alignment: Alignment.centerRight, child: trailing),
          ),
        ],
      ),
    );
  }
}

class KagiSectionLabel extends StatelessWidget {
  const KagiSectionLabel(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: space(2), bottom: space(2.5)),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: KagiColors.of(context).textFaint,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class KagiActionRow extends StatelessWidget {
  const KagiActionRow({super.key, required this.title, this.note, this.onTap});

  final String title;
  final String? note;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: space(2.5)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KagiRadius.lg),
        child: Container(
          padding: EdgeInsets.all(space(4)),
          decoration: BoxDecoration(
            color: KagiColors.of(context).panel,
            border: Border.all(color: KagiColors.of(context).line),
            borderRadius: BorderRadius.circular(KagiRadius.lg),
            boxShadow: kagiSoftShadow(context),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.bodyLarge),
                    if (note != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          note!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                '›',
                style: TextStyle(
                  color: KagiColors.of(context).textFaint,
                  fontSize: 18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const double kPhoneWidth = 430;

const double kPhoneMaxHeight = 932;

class PhoneFrame extends StatelessWidget {
  const PhoneFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final size = media.size;
    if (size.width <= kPhoneWidth + 80) return child;

    final framed = size.height >= 720;
    final height = framed
        ? (size.height - 48 < kPhoneMaxHeight
              ? size.height - 48
              : kPhoneMaxHeight)
        : size.height;
    final radius = framed ? KagiRadius.xl * 1.6 : 0.0;

    return ColoredBox(
      color: Theme.of(context).brightness == Brightness.light
          ? const Color(0xFFDDE3EC)
          : const Color(0xFF07090C),
      child: Center(
        child: Container(
          width: kPhoneWidth,
          height: height,
          decoration: BoxDecoration(
            color: KagiColors.of(context).bg,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: KagiColors.of(context).line),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 40,
                spreadRadius: 4,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: MediaQuery(
            data: media.copyWith(
              size: Size(kPhoneWidth, height),
              padding: EdgeInsets.zero,
              viewPadding: EdgeInsets.zero,
              viewInsets: EdgeInsets.zero,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class KagiRoute<T> extends MaterialPageRoute<T> {
  KagiRoute({required super.builder, super.settings});

  @override
  RoutePopDisposition get popDisposition => RoutePopDisposition.doNotPop;
}

class KagiSelectionBar extends StatelessWidget {
  const KagiSelectionBar({
    super.key,
    required this.count,
    required this.onDelete,
    this.primaryLabel,
    this.onPrimary,
    this.emptyLabel = '選んでください',
  });

  final int count;
  final VoidCallback? onDelete;

  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String emptyLabel;

  @override
  Widget build(BuildContext context) {
    final delete = OutlinedButton(
      onPressed: onDelete,
      style: OutlinedButton.styleFrom(
        foregroundColor: KagiColors.of(context).danger,
        side: BorderSide(color: KagiColors.of(context).line),
        minimumSize: const Size(0, 44),
      ),
      child: Text(primaryLabel == null ? '削除する' : '削除'),
    );
    return Container(
      padding: EdgeInsets.fromLTRB(space(5), space(3), space(5), space(3)),
      decoration: BoxDecoration(
        color: KagiColors.of(context).panel,
        border: Border(top: BorderSide(color: KagiColors.of(context).line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            count == 0 ? emptyLabel : '$count 件を選択中',
            textAlign: TextAlign.center,
            maxLines: 1,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SizedBox(height: space(2)),
          if (primaryLabel == null)
            delete
          else
            Row(
              children: [
                Expanded(child: delete),
                SizedBox(width: space(3)),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    onPressed: onPrimary,
                    style: FilledButton.styleFrom(
                      backgroundColor: KagiColors.of(context).accentDark,
                      minimumSize: const Size(0, 44),
                    ),
                    child: Text(primaryLabel!),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// メモ・予定の色を選ぶ丸。見た目は直径 32 のまま、押せる所は 44×44（指で押しやすく、読み上げでも色の名前が分かる）
class KagiColorPicker extends StatelessWidget {
  const KagiColorPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      children: [
        for (var i = 0; i < tagColors.length; i++)
          Semantics(
            button: true,
            selected: value == i,
            label: '色: ${tagColorNames[i]}',
            excludeSemantics: true,
            onTap: () => onChanged(i),
            child: InkWell(
              onTap: () => onChanged(i),
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: tagColors[i],
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: value == i
                            ? KagiColors.of(context).text
                            : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

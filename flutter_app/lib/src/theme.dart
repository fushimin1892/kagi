library;

import 'package:flutter/material.dart';

class KagiColors {
  const KagiColors({
    required this.bg,
    required this.panel,
    required this.panel2,
    required this.panel3,
    required this.line,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.accent,
    required this.accentDark,
    required this.violet,
    required this.ok,
    required this.warn,
    required this.danger,
  });

  final Color bg, panel, panel2, panel3, line, text, textDim, textFaint;
  final Color accent, accentDark, violet, ok, warn, danger;

  static const dark = KagiColors(
    bg: Color(0xFF0B0E14),
    panel: Color(0xFF151A23),
    panel2: Color(0xFF1C222D),
    panel3: Color(0xFF252C39),
    line: Color(0xFF2E3747),
    text: Color(0xFFE8ECF3),
    textDim: Color(0xFFA6B0C0),
    textFaint: Color(0xFF98A3B6),
    accent: Color(0xFF7FA6FF),
    accentDark: Color(0xFF315FC9),
    violet: Color(0xFFAB8AFF),
    ok: Color(0xFF3DDC97),
    warn: Color(0xFFFFB648),
    danger: Color(0xFFFF8383),
  );
  static const light = KagiColors(
    bg: Color(0xFFF3F5F9),
    panel: Color(0xFFFFFFFF),
    panel2: Color(0xFFEEF1F6),
    panel3: Color(0xFFE3E8F0),
    line: Color(0xFFD6DDE8),
    text: Color(0xFF172033),
    textDim: Color(0xFF46556C),
    textFaint: Color(0xFF52617A),
    accent: Color(0xFF245BC4),
    accentDark: Color(0xFF245BC4),
    violet: Color(0xFF7141C4),
    ok: Color(0xFF127747),
    warn: Color(0xFF8A5800),
    danger: Color(0xFFBA303B),
  );

  static KagiColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light ? light : dark;
}

/// 設定の行のアイコンの色（管理画面の --c-* と同じ）。項目ごとに色を決めて、ひと目で見分けられるようにする
class KagiHues {
  static const blue = Color(0xFF3B82F6);
  static const purple = Color(0xFF8B5CF6);
  static const pink = Color(0xFFEC4899);
  static const orange = Color(0xFFF59E0B);
  static const green = Color(0xFF10B981);
  static const teal = Color(0xFF0EA5A4);
  static const red = Color(0xFFEF4444);
  static const gray = Color(0xFF8A94A6);

  /// 画面ごとの色（設定の件数の箱と同じ）: メモ=橙、カレンダー=青、動画=桃、共有リンク=緑、設定=紫
  static const notes = orange;
  static const calendar = blue;
  static const videos = pink;
  static const shares = green;
  static const settings = purple;

  /// 文字に使うときの色。明るい表示では濃く、暗い表示では明るくして読みやすくする
  static Color text(BuildContext context, Color hue) =>
      Theme.of(context).brightness == Brightness.light
      ? Color.lerp(hue, Colors.black, 0.32)!
      : Color.lerp(hue, Colors.white, 0.25)!;
}

const List<Color> tagColors = [
  Color(0xFF5B8CFF),
  Color(0xFF8B5CF6),
  Color(0xFF3DDC97),
  Color(0xFFFFB648),
  Color(0xFFFF6B6B),
  Color(0xFFF472B6),
];

/// 読み上げ用の色の名前（tagColors と同じ順）
const List<String> tagColorNames = ['青', '紫', '緑', 'オレンジ', '赤', 'ピンク'];

double space(double units) => units * 4;

class KagiRadius {
  const KagiRadius._();

  static const sm = 8.0;
  static const md = 14.0;
  static const lg = 18.0;
  static const xl = 22.0;
  static const pill = 999.0;
}

ThemeData buildKagiTheme({Brightness brightness = Brightness.dark}) {
  final colors = brightness == Brightness.light
      ? KagiColors.light
      : KagiColors.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: colors.accent,
    brightness: brightness,
    primary: colors.accent,
    secondary: colors.violet,
    surface: colors.panel,
    error: colors.danger,
    onPrimary: Colors.white,
    onSurface: colors.text,
  );

  return ThemeData(
    useMaterial3: true,
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: const ZoomPageTransitionsBuilder(),
      },
    ),
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: colors.bg,
    splashFactory: InkRipple.splashFactory,
    textTheme: TextTheme(
      displayLarge: TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        color: colors.text,
        letterSpacing: -0.3,
        height: 1.2,
      ),
      headlineSmall: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: colors.text,
        letterSpacing: -0.1,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: colors.text,
      ),
      bodyLarge: TextStyle(fontSize: 15, color: colors.text, height: 1.5),
      bodyMedium: TextStyle(fontSize: 14, color: colors.textDim, height: 1.5),
      bodySmall: TextStyle(
        fontSize: 12.5,
        color: colors.textFaint,
        height: 1.4,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.panel2,
      contentPadding: EdgeInsets.symmetric(
        horizontal: space(3.5),
        vertical: space(3.5),
      ),
      hintStyle: TextStyle(color: colors.textFaint, fontSize: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(KagiRadius.md),
        borderSide: BorderSide(color: colors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(KagiRadius.md),
        borderSide: BorderSide(color: colors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(KagiRadius.md),
        borderSide: BorderSide(color: colors.accent, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(KagiRadius.md),
        borderSide: BorderSide(color: colors.danger),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: colors.accentDark,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        elevation: 0,
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KagiRadius.md),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.text,
        backgroundColor: colors.panel,
        minimumSize: const Size.fromHeight(52),
        side: BorderSide(color: colors.line),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KagiRadius.md),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: colors.textDim),
    ),
    dividerTheme: DividerThemeData(color: colors.line, thickness: 1, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? colors.accent
              : colors.textDim,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: colors.panel3,
      contentTextStyle: TextStyle(color: colors.text),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KagiRadius.md),
      ),
    ),
  );
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/theme.dart';
import 'package:kagi/src/widgets/ui.dart';

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool still = false,
}) {
  return MaterialApp(
    theme: buildKagiTheme(brightness: brightness),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  for (final brightness in Brightness.values) {
    for (final variant in KagiButtonVariant.values) {
      testWidgets('処理中のくるくるが背景に溶けない（${variant.name}・${brightness.name}）', (
        tester,
      ) async {
        await tester.pumpWidget(
          _host(
            KagiButton(
              label: '保存',
              onPressed: () {},
              busy: true,
              variant: variant,
            ),
            brightness: brightness,
          ),
        );
        final spinner = tester.widget<CircularProgressIndicator>(
          find.byType(CircularProgressIndicator),
        );
        final colors = brightness == Brightness.light
            ? KagiColors.light
            : KagiColors.dark;
        expect(spinner.color, isNot(Colors.white));
        expect(spinner.color, isNot(colors.bg));
      });
    }
  }

  testWidgets('押している間だけ少し縮み、離すと戻る', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(KagiButton(label: '送る', onPressed: () => taps++)),
    );
    double scale() =>
        tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    expect(scale(), 1);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('送る')),
    );
    await tester.pump();
    expect(scale(), lessThan(1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(taps, 1);
  });

  testWidgets('押せない・処理中・動きを減らす設定では縮まない', (tester) async {
    await tester.pumpWidget(_host(const KagiButton(label: '送る')));
    expect(find.byType(AnimatedScale), findsNothing);
    await tester.pumpWidget(
      _host(KagiButton(label: '送る', onPressed: () {}, busy: true)),
    );
    expect(find.byType(AnimatedScale), findsNothing);
    await tester.pumpWidget(
      _host(KagiButton(label: '送る', onPressed: () {}), still: true),
    );
    expect(find.byType(AnimatedScale), findsNothing);
  });

  testWidgets('読み上げで処理中と分かる', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(KagiButton(label: '保存', onPressed: () {}, busy: true)),
    );
    expect(find.bySemanticsLabel(RegExp('処理中')), findsOneWidget);
    handle.dispose();
  });
}

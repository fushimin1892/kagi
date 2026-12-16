// 押しやすさ（押せる所の大きさ）と、読み上げで分かること
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/theme.dart';
import 'package:kagi/src/widgets/pin_pad.dart';
import 'package:kagi/src/widgets/recovery_key_card.dart';
import 'package:kagi/src/widgets/ui.dart';

void main() {
  testWidgets('色の丸: 押せる所は 44×44 以上、読み上げで色の名前と選択中が分かる', (tester) async {
    var picked = -1;
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKagiTheme(brightness: Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => KagiColorPicker(
              value: 2,
              onChanged: (i) => setState(() => picked = i),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < tagColors.length; i++) {
      final finder = find.bySemanticsLabel('色: ${tagColorNames[i]}');
      expect(finder, findsOneWidget);
      final size = tester.getSize(finder);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
    }
    expect(
      tester.getSemantics(find.bySemanticsLabel('色: 緑')),
      isSemantics(
        label: '色: 緑',
        isButton: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.bySemanticsLabel('色: 赤'));
    expect(picked, 4);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });

  testWidgets('押せる所の大きさの目安（Android 48dp）を満たす', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKagiTheme(brightness: Brightness.dark),
        home: Scaffold(body: KagiColorPicker(value: 0, onChanged: (_) {})),
      ),
    );
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    handle.dispose();
  });

  // 読み上げ（VoiceOver・TalkBack）で「ダブルタップ」したときに、本当に押されること
  testWidgets('読み上げから押せる: 回復キーの確認のチェック', (tester) async {
    final handle = tester.ensureSemantics();
    var done = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKagiTheme(brightness: Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: RecoveryKeyCard(
              code: 'AAAA-BBBB-CCCC-DDDD',
              onDone: () => done++,
            ),
          ),
        ),
      ),
    );
    final check = find.bySemanticsLabel(RegExp('控えました。なくすと'));
    expect(
      tester.getSemantics(check),
      isSemantics(isChecked: false, hasTapAction: true),
    );
    tester.semantics.tap(find.semantics.byLabel(RegExp('控えました。なくすと')));
    await tester.pump();
    expect(tester.getSemantics(check), isSemantics(isChecked: true));
    handle.dispose();
  });

  testWidgets('読み上げから押せる: PIN の数字キー', (tester) async {
    final handle = tester.ensureSemantics();
    var value = '';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKagiTheme(brightness: Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => PinPad(
              value: value,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    tester.semantics.tap(find.semantics.byLabel('7'));
    await tester.pump();
    expect(value, '7');
    handle.dispose();
  });
}

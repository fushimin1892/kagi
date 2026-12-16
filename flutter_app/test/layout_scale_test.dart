// 文字を大きくした設定（2 倍）・小さい画面（320×568）でも、画面がはみ出さない・欠けないことを確かめる
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/data.dart';
import 'package:kagi/src/media.dart';
import 'package:kagi/src/screens/calendar_screen.dart';
import 'package:kagi/src/screens/login_screen.dart';
import 'package:kagi/src/screens/notes_screen.dart';
import 'package:kagi/src/screens/settings_screen.dart';
import 'package:kagi/src/screens/videos_screen.dart';
import 'package:kagi/src/vault.dart';
import 'package:kagi/src/screens/recover_screen.dart';
import 'package:kagi/src/screens/register_screen.dart';
import 'package:kagi/src/screens/server_setup_screen.dart';
import 'package:kagi/src/session.dart';
import 'package:kagi/src/theme.dart';
import 'package:kagi/src/theme_preference.dart';
import 'package:kagi/src/uploads.dart';
import 'package:kagi/src/widgets/pin_pad.dart';

SessionController? _last;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 端末の保存場所（プラグイン）は、テストでは使えないので空を返す
  setUpAll(() {
    const channels = [
      'plugins.it_nomads.com/flutter_secure_storage',
      'plugins.flutter.io/path_provider',
    ];
    for (final name in channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
  });

  Future<void> pumpAt(
    WidgetTester tester,
    Widget child, {
    double scale = 2.0,
    Size size = const Size(320, 568),
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = SessionController();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKagiTheme(brightness: brightness),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: inner!,
        ),
        home: ThemePreferenceScope(
          controller: ThemeController(),
          child: SessionScope(notifier: session, child: child),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    _last = session;
  }

  // 起動の処理が残す待ち時間を、終わる前に片付ける
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    _last?.dispose();
    _last = null;
    await tester.pump(const Duration(minutes: 10));
  }

  final screens = <String, Widget Function()>{
    'ログイン': () => const LoginScreen(),
    '新規登録': () => const RegisterScreen(),
    '回復': () => const RecoverScreen(),
    'サーバーの設定': () => const ServerSetupScreen(),
    'PIN の入力': () => Scaffold(
      body: SafeArea(
        child: Center(
          child: PinPad(value: '123', onChanged: (_) {}, submitLabel: '解除'),
        ),
      ),
    ),
  };

  for (final entry in screens.entries) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('${entry.key}: 文字 $scale 倍・小さい画面でもはみ出さない', (tester) async {
        await pumpAt(tester, entry.value(), scale: scale);
        final error = tester.takeException();
        await finish(tester);
        expect(error, isNull);
      });
    }
  }

  // ログインした後の画面（メモ・カレンダー・動画・設定）も、長い題名・大きい文字で確かめる
  DataController sampleData() {
    final data = DataController(List<int>.filled(32, 7));
    final today = DateTime.now();
    String key(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    data
      ..notes = [
        for (var i = 0; i < 6; i++)
          Note(
            id: 'n$i',
            title: 'とても長いメモの題名がここに入ります（$i 番目・折り返しの確認）',
            body: '本文の一部が一覧に出ます。' * 4,
            color: i % 6,
            pinned: i == 0,
            updatedAt: today.millisecondsSinceEpoch,
            createdAt: today.millisecondsSinceEpoch,
          ),
      ]
      ..events = [
        Event(
          id: 'e1',
          title: '長い予定の題名（会議室の予約と資料の準備をする）',
          date: key(today),
          allDay: false,
          startMin: 9 * 60 + 30,
          endMin: 11 * 60,
          memo: 'メモ',
        ),
        Event(id: 'e2', title: '終日の予定', date: key(today)),
      ]
      ..videos = [
        for (var i = 0; i < 3; i++)
          StoredVideo(
            id: 'v$i',
            name: 'とても長い動画の名前_2026年10月14日_家族旅行の思い出_$i.mp4',
            mimeType: 'video/mp4',
            totalSize: 123456789,
            chunkSize: 1 << 20,
            chunks: 118,
            nonce: 'AAAA',
            encryptedSize: 123456789,
            createdAt: today.millisecondsSinceEpoch,
            wrappedKey: const c.Sealed('AAAA', 'AAAA'),
            readable: true,
            durationMs: 754000,
          ),
      ];
    data.eventsByDate = Vault.groupByDate(data.events);
    data.loading = false;
    return data;
  }

  final inside = <String, Widget Function()>{
    'メモ': () => const NotesScreen(),
    'カレンダー': () => const CalendarScreen(),
    '動画': () => const VideosScreen(),
    '設定': () => const SettingsScreen(),
  };
  for (final entry in inside.entries) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('ログイン後の${entry.key}: 文字 $scale 倍・小さい画面でもはみ出さない', (
        tester,
      ) async {
        final data = sampleData();
        await pumpAt(
          tester,
          DataScope(
            notifier: data,
            child: Scaffold(body: SafeArea(child: entry.value())),
          ),
          scale: scale,
        );
        // 画面の下の方まで流して、途中の部品も確かめる
        final scrollables = find.byType(Scrollable);
        if (scrollables.evaluate().isNotEmpty) {
          await tester.drag(scrollables.first, const Offset(0, -2000));
          await tester.pump(const Duration(milliseconds: 300));
        }
        final error = tester.takeException();
        await finish(tester);
        data.dispose();
        expect(error, isNull);
      });
    }
  }

  testWidgets('入力欄は、キーボードに打った言葉を覚えさせない', (tester) async {
    for (final screen in [const LoginScreen(), const RegisterScreen()]) {
      await pumpAt(tester, screen, scale: 1.0, size: const Size(400, 900));
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields, isNotEmpty);
      for (final field in fields) {
        expect(field.enableIMEPersonalizedLearning, isFalse);
      }
      await finish(tester);
    }
  });

  testWidgets('動画を送っている間も「動画を追加」ボタンが画面に見えている', (tester) async {
    final data = sampleData();
    UploadQueue.instance.add([
      for (var i = 0; i < 12; i++)
        PickedVideo(
          path: '/nonexistent/v$i.mp4',
          name: 'とても長い動画の名前_$i.mp4',
          size: 1000000,
        ),
    ], List<int>.filled(32, 7));
    for (final scale in [1.0, 2.0]) {
      await pumpAt(
        tester,
        DataScope(
          notifier: data,
          child: const Scaffold(body: SafeArea(child: VideosScreen())),
        ),
        scale: scale,
      );
      await tester.pump(const Duration(seconds: 1));
      final add = find.textContaining('動画を追加（まとめて選べます）');
      expect(add, findsOneWidget);
      expect(
        add.hitTestable(),
        findsOneWidget,
        reason: '文字 $scale 倍でも押せる位置にある',
      );
      final error = tester.takeException();
      await finish(tester);
      expect(error, isNull);
    }
    UploadQueue.instance.reset();
    data.dispose();
  });
}

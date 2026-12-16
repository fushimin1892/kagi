// iPhone（シミュレーター）で、Tor と証明書の固定が本当に動くかを 1 段ずつ確かめる。
// GitHub Actions の ios-tor-check.yml から動かす
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kagi/src/kagi_http.dart';
import 'package:kagi/src/tls_roots.dart';
import 'package:kagi/src/tor.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Tor on iOS, step by step', (tester) async {
    final results = <String, String>{};
    Future<void> step(String name, Future<Object?> Function() run) async {
      final started = DateTime.now();
      try {
        final value = await run();
        results[name] =
            'OK ${DateTime.now().difference(started).inMilliseconds}ms $value';
      } catch (err) {
        results[name] =
            'NG ${DateTime.now().difference(started).inMilliseconds}ms $err';
      }
      // ignore: avoid_print
      print('KAGI-STEP $name: ${results[name]}');
    }

    // 失敗したときの本当の理由が見えるよう、通信の部品をそのまま使う
    final client = createKagiHttpClient();
    Future<String> health(String base, int seconds) async {
      final r = await client
          .get(Uri.parse('$base/api/health'))
          .timeout(Duration(seconds: seconds));
      return '${r.statusCode} ${r.body.length}b';
    }

    await step(
      '1 direct pinned clearnet',
      () => health(kagiClearnetBase, 30),
    );
    // KAGI_TEST_BRIDGES のときは、最初から Snowflake（ブリッジ）だけでつなぐ
    const bridges = bool.fromEnvironment('KAGI_TEST_BRIDGES');
    await step('2 tor start${bridges ? ' (snowflake)' : ''}', () async {
      final starting = KagiTor.start(timeout: const Duration(seconds: 240));
      if (bridges) await KagiTor.useBridges();
      return starting;
    });
    await step(
      '3 clearnet via tor',
      () => health(kagiClearnetBase, 90),
    );
    await step(
      '4 onion via tor',
      () => health('https://$kagiOnionHost', 120),
    );
    // ignore: avoid_print
    print('KAGI-SUMMARY $results');
    expect(results.values.where((v) => v.startsWith('NG')), isEmpty);
  });
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/storage.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );

  test('鍵の保存失敗を成功扱いしない', () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'storage_unavailable');
    });
    await expectLater(
      KagiStorage.setServer('https://example.com'),
      throwsStateError,
    );
  });

  test('端末消去はセッション削除失敗でも PIN 削除を試みエラーを返す', () async {
    final deleted = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'delete') {
        final key = (call.arguments as Map)['key'] as String;
        deleted.add(key);
        if (key == 'kagi.session') {
          throw PlatformException(code: 'delete_failed');
        }
      }
      return null;
    });
    await expectLater(KagiStorage.wipeDevice(), throwsStateError);
    expect(deleted, containsAll(['kagi.session', 'kagi.pin']));
  });

  test('PIN の試行回数が保存できない場合はゼロ回として続行しない', () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => null,
    );
    await expectLater(KagiStorage.bumpPinFailure(), throwsStateError);
  });
}

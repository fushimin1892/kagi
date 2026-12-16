import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/lock_guard.dart';

void main() {
  test('Kagi が開いた画面の間と、戻ってから少しの間は「外へ行っている」', () {
    fakeAsync((async) {
      expect(LockGuard.active, isFalse);
      var done = false;
      LockGuard.during(() async {
        expect(LockGuard.active, isTrue);
        await Future<void>.delayed(const Duration(seconds: 5));
      }).then((_) => done = true);
      async.elapse(const Duration(seconds: 1));
      expect(LockGuard.active, isTrue);
      async.elapse(const Duration(seconds: 5));
      expect(done, isTrue);
      // 戻った知らせが遅れて届いても、まだロックしない
      expect(LockGuard.active, isTrue);
      async.elapse(const Duration(seconds: 3));
      expect(LockGuard.active, isFalse);
    });
  });

  test('失敗しても印は下りる', () {
    fakeAsync((async) {
      LockGuard.during<void>(() async => throw StateError('x')).catchError((_) {});
      async.elapse(const Duration(seconds: 3));
      expect(LockGuard.active, isFalse);
    });
  });
}

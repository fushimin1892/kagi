library;

// 動画を送るときのチャンクの中身（元の動画の部分と、大きさをそろえる詰め物の部分）の割り振り。
// 大きな動画は詰め物が 1 チャンクより大きく、チャンクが丸ごと詰め物になることがある
import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/crypto.dart' as c;
import 'package:kagi/src/media.dart';

void main() {
  void checkAll(int realSize, int chunkSize) {
    final total = c.paddedLength(realSize + 16, minimum: 0);
    final chunks = (total + chunkSize - 1) ~/ chunkSize;
    var readSoFar = 0;
    var padSoFar = 0;
    var fullyPadded = 0;
    for (var i = 0; i < chunks; i++) {
      final p = Media.chunkPlan(i, chunkSize, total, realSize);
      final length = i == chunks - 1 ? total - i * chunkSize : chunkSize;
      final read = p.readEnd - p.readStart;
      final pad = p.padTo - p.padFrom;
      expect(read + pad, length, reason: 'チャンク $i の大きさ');
      if (read > 0) expect(p.readStart, readSoFar, reason: 'チャンク $i は続きから読む');
      if (pad > 0) expect(p.padFrom, padSoFar, reason: 'チャンク $i の詰め物は続きから');
      if (read == 0) fullyPadded++;
      readSoFar += read;
      padSoFar += pad;
    }
    expect(readSoFar, realSize, reason: '元の動画を全部読む');
    expect(padSoFar, total - realSize, reason: '詰め物を全部入れる');
    if (total - realSize >= 2 * chunkSize) {
      expect(fullyPadded, greaterThan(0), reason: '丸ごと詰め物のチャンクも正しく作る');
    }
  }

  test('iPhone で失敗した大きさ（907MB・4MB ずつ）でも、全部のチャンクを作れる', () {
    checkAll(951000000, 4 * 1024 * 1024);
  });

  test('iPhone で失敗した大きさ（410MB・1MB ずつ）でも、全部のチャンクを作れる', () {
    checkAll(429900000, 1024 * 1024);
  });

  test('いろいろな大きさで、読む部分と詰め物がすき間なく続く', () {
    for (final size in [
      1,
      1000,
      1024 * 1024 - 7,
      3 * 1024 * 1024 + 517119,
      130 * 1024 * 1024 + 3,
      600 * 1024 * 1024 + 12345,
      2 * 1024 * 1024 * 1024 + 99,
    ]) {
      checkAll(size, size > 512 * 1024 * 1024 ? 4 * 1024 * 1024 : 1024 * 1024);
    }
  });
}

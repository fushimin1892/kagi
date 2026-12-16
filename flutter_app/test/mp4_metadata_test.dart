import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/mp4_metadata.dart';

Uint8List box(String type, List<int> payload, {bool large = false}) {
  final out = BytesBuilder();
  final size = payload.length + (large ? 16 : 8);
  if (large) {
    out.add([0, 0, 0, 1]);
    out.add(latin1.encode(type));
    out.add([
      0,
      0,
      0,
      0,
      (size >> 24) & 255,
      (size >> 16) & 255,
      (size >> 8) & 255,
      size & 255,
    ]);
  } else {
    out.add([
      (size >> 24) & 255,
      (size >> 16) & 255,
      (size >> 8) & 255,
      size & 255,
    ]);
    out.add(latin1.encode(type));
  }
  out.add(payload);
  return out.toBytes();
}

List<int> join(List<List<int>> parts) => [for (final p in parts) ...p];

// 作成日時・更新日時に 0xAB を入れた mvhd / tkhd / mdhd（version 0）
List<int> timed(int version) => [
  version,
  0,
  0,
  0,
  ...List.filled(version == 1 ? 16 : 8, 0xAB),
  1,
  2,
  3,
  4,
];

List<int> hdlr(String kind) => [
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  ...ascii.encode(kind),
  ...List.filled(12, 0),
  0,
];

const location = '+35.6895+139.6917+040.000/';

/// iPhone の動画に似せた moov（映像トラック・時刻つきメタデータのトラック・場所・機種）
Uint8List iphoneMoov() => box(
  'moov',
  join([
    box('mvhd', timed(0)),
    box(
      'trak',
      join([
        box('tkhd', timed(1)),
        box(
          'mdia',
          join([
            box('mdhd', timed(0)),
            box('hdlr', hdlr('vide')),
            box(
              'minf',
              box('stbl', box('stco', [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0x30])),
            ),
          ]),
        ),
        box('udta', box('©xyz', ascii.encode(location))),
      ]),
    ),
    box(
      'trak',
      join([
        box('tkhd', timed(0)),
        box(
          'mdia',
          join([
            box('hdlr', hdlr('meta')),
            box('minf', ascii.encode('mebx $location')),
          ]),
        ),
      ]),
    ),
    box('udta', box('©mak', ascii.encode('Apple iPhone 15'))),
    box(
      'meta',
      join([
        box('hdlr', hdlr('mdta')),
        box('keys', ascii.encode('com.apple.quicktime.location.ISO6709')),
        box('ilst', ascii.encode(location)),
      ]),
      large: true,
    ),
  ]),
);

bool contains(Uint8List hay, String needle) =>
    latin1.decode(hay).contains(needle);

void main() {
  test('場所・機種・日時を消し、大きさと映像の位置は変えない', () {
    final moov = iphoneMoov();
    final before = Uint8List.fromList(moov);
    expect(contains(moov, location), isTrue);

    scrubMoov(moov);

    expect(moov.length, before.length);
    expect(contains(moov, location), isFalse);
    expect(contains(moov, 'iPhone'), isFalse);
    expect(contains(moov, 'ISO6709'), isFalse);
    expect(moov.contains(0xAB), isFalse);
    // 映像トラックと stco（映像データの位置）は残る
    expect(contains(moov, 'vide'), isTrue);
    expect(contains(moov, 'stco'), isTrue);
    final stco = latin1.decode(moov).indexOf('stco');
    expect(
      moov.sublist(stco - 4, stco + 16),
      before.sublist(stco - 4, stco + 16),
    );
    // 書き換えた後も箱の並びとして読める
    expect(() => scrubMoov(moov), returnsNormally);
  });

  test('消した箱は free になる', () {
    final udta = box('udta', ascii.encode(location));
    blankBox(udta, readBoxHeader(udta, 0, udta.length));
    expect(ascii.decode(udta.sublist(4, 8)), 'free');
    expect(udta.sublist(8).every((b) => b == 0), isTrue);
  });

  test('壊れた箱は読まずに止める', () {
    final broken = box('moov', box('udta', [1, 2, 3]));
    broken[11] = 0xFF; // udta の大きさを親より大きくする
    expect(() => scrubMoov(broken), throwsFormatException);
    expect(() => scrubMoov(box('ftyp', [1, 2, 3, 4])), throwsFormatException);
  });

  test('MOV の印（qt）を MP4 の印（isom）に付け替え、大きさは変えない', () {
    final ftyp = box(
      'ftyp',
      join([
        ascii.encode('qt  '),
        [0, 0, 0, 0],
        ascii.encode('qt  '),
      ]),
    );
    final size = ftyp.length;
    markAsMp4(ftyp);
    expect(ftyp.length, size);
    expect(contains(ftyp, 'qt  '), isFalse);
    expect(latin1.decode(ftyp.sublist(8, 12)), 'isom');
    expect(ftyp.sublist(12, 16), [0, 0, 2, 0]);
  });

  test('撮影日時が入ったファイル名は日時の分からない名前にする', () {
    expect(safeVideoName('VID_20261008_121400.mp4'), '動画.mp4');
    expect(safeVideoName('PXL_20261008_031400123.mp4'), '動画.mp4');
    expect(safeVideoName('Screen_Recording_2026-10-08.mp4'), '動画.mp4');
    expect(safeVideoName('1791428116000.mp4'), '動画.mp4');
    expect(safeVideoName('IMG_1234.MOV'), 'IMG_1234.MOV');
    expect(safeVideoName('運動会.mp4'), '運動会.mp4');
  });
}

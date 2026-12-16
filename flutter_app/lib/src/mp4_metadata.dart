import 'dart:typed_data';

// MP4 / MOV（iPhone の動画）の入れ物から、撮影場所・機種・撮影日時などのメタデータを消す。
// 映像と音声のデータには触れない。消す箱は同じ大きさの free 箱（中身は 0）に置き換えるので、
// 映像データの位置（stco / co64）がずれず、録画し直さなくても再生できる。

/// メタデータを入れる箱。どこにあっても free 箱にする
const _metadataTypes = {'udta', 'meta', 'uuid'};

/// 中に箱を持ち、さらに調べる箱
const _containerTypes = {'moov', 'trak', 'mdia', 'minf'};

/// 作成日時・更新日時を持つ箱
const _timeTypes = {'mvhd', 'tkhd', 'mdhd'};

class Mp4Box {
  const Mp4Box(this.offset, this.size, this.headerLength, this.type);

  final int offset;
  final int size;
  final int headerLength;
  final String type;

  int get end => offset + size;
}

/// [bytes] の [offset] にある箱の見出しを読む。[limit] は親の箱（またはファイル）の終わり
Mp4Box readBoxHeader(Uint8List bytes, int offset, int limit) {
  if (offset + 8 > bytes.length || offset + 8 > limit) {
    throw const FormatException('動画の形式を読み取れません');
  }
  var size = _u32(bytes, offset);
  final type = String.fromCharCodes(bytes, offset + 4, offset + 8);
  var headerLength = 8;
  if (size == 1) {
    if (offset + 16 > bytes.length) {
      throw const FormatException('動画の形式を読み取れません');
    }
    size = _u32(bytes, offset + 8) * 0x100000000 + _u32(bytes, offset + 12);
    headerLength = 16;
  } else if (size == 0) {
    size = limit - offset;
  }
  if (size < headerLength || offset + size > limit) {
    throw const FormatException('動画の形式を読み取れません');
  }
  return Mp4Box(offset, size, headerLength, type);
}

/// ftyp 箱（[ftyp] の全体）を MP4 の印に付け替える（MOV の 'qt  ' を 'isom' に）。
/// 大きさは変えないので、映像データの位置はずれない
void markAsMp4(Uint8List ftyp) {
  final box = readBoxHeader(ftyp, 0, ftyp.length);
  if (box.type != 'ftyp' || box.size != ftyp.length) {
    throw const FormatException('動画の形式を読み取れません');
  }
  final start = box.headerLength;
  if (start + 8 > ftyp.length) throw const FormatException('動画の形式を読み取れません');
  ftyp.setRange(start, start + 4, 'isom'.codeUnits);
  ftyp.fillRange(start + 4, start + 8, 0);
  ftyp[start + 6] = 0x02; // 版 512（isom の決まりの値）
  for (var at = start + 8; at + 4 <= ftyp.length; at += 4) {
    if (String.fromCharCodes(ftyp, at, at + 4) == 'qt  ') {
      ftyp.setRange(at, at + 4, 'isom'.codeUnits);
    }
  }
}

/// 撮影日時が入っていそうなファイル名（VID_20261008_121400.mp4、PXL_20261008…、
/// Screen_Recording_2026-10-08 など）は、日時が分からない名前にする。
/// 名前は暗号化して保存するが、復号したあとにも撮影日時が分からないようにする
String safeVideoName(String name) {
  final datey = RegExp(
    r'(19|20)\d{2}[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])',
  );
  final longDigits = RegExp(r'\d{10,}'); // 1791428116 のような時刻の数字
  if (datey.hasMatch(name) || longDigits.hasMatch(name)) return '動画.mp4';
  return name;
}

bool isMetadataBox(String type) => _metadataTypes.contains(type);

/// 箱を free 箱にし、中身を 0 で埋める（大きさはそのまま）
void blankBox(Uint8List bytes, Mp4Box box) {
  bytes.setRange(box.offset + 4, box.offset + 8, 'free'.codeUnits);
  bytes.fillRange(box.offset + box.headerLength, box.end, 0);
}

/// moov 箱（[moov] の全体）からメタデータを消す
void scrubMoov(Uint8List moov) {
  final box = readBoxHeader(moov, 0, moov.length);
  if (box.type != 'moov' || box.size != moov.length) {
    throw const FormatException('動画の形式を読み取れません');
  }
  _scrubChildren(moov, box);
}

void _scrubChildren(Uint8List bytes, Mp4Box parent) {
  var offset = parent.offset + parent.headerLength;
  while (offset < parent.end) {
    final child = readBoxHeader(bytes, offset, parent.end);
    if (isMetadataBox(child.type)) {
      blankBox(bytes, child);
    } else if (child.type == 'trak' && _handlerOf(bytes, child) == 'meta') {
      // 時刻つきのメタデータだけを持つトラック（映像・音声ではない）は丸ごと消す
      blankBox(bytes, child);
    } else if (_containerTypes.contains(child.type)) {
      _scrubChildren(bytes, child);
    } else if (_timeTypes.contains(child.type)) {
      _clearTimes(bytes, child);
    }
    offset = child.end;
  }
}

/// trak の中の mdia/hdlr にあるトラックの種類（vide / soun / meta など）
String? _handlerOf(Uint8List bytes, Mp4Box trak) {
  final mdia = _child(bytes, trak, 'mdia');
  if (mdia == null) return null;
  final hdlr = _child(bytes, mdia, 'hdlr');
  if (hdlr == null) return null;
  final at = hdlr.offset + hdlr.headerLength + 8;
  if (at + 4 > hdlr.end) return null;
  return String.fromCharCodes(bytes, at, at + 4);
}

Mp4Box? _child(Uint8List bytes, Mp4Box parent, String type) {
  var offset = parent.offset + parent.headerLength;
  while (offset < parent.end) {
    final child = readBoxHeader(bytes, offset, parent.end);
    if (child.type == type) return child;
    offset = child.end;
  }
  return null;
}

/// mvhd / tkhd / mdhd の作成日時・更新日時を 0 にする
void _clearTimes(Uint8List bytes, Mp4Box box) {
  final start = box.offset + box.headerLength;
  if (start + 4 > box.end) return;
  final length = bytes[start] == 1 ? 16 : 8;
  if (start + 4 + length > box.end) return;
  bytes.fillRange(start + 4, start + 4 + length, 0);
}

// ブラウザ版（JavaScript）でもあふれないよう、ビット演算ではなく掛け算で組み立てる
int _u32(Uint8List b, int i) =>
    b[i] * 0x1000000 + b[i + 1] * 0x10000 + b[i + 2] * 0x100 + b[i + 3];

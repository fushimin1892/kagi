library;

import 'dart:io';
import 'dart:typed_data';

import 'storage.dart';

const int cipherLimitBytes = 1024 * 1024 * 1024;

class CipherStore {
  const CipherStore._();

  static final _safeId = RegExp(r'^[A-Za-z0-9_-]{8,64}$');

  static Directory? _videoDir(String videoId, {bool create = false}) {
    final root = KagiStorage.cipherDirectory();
    if (root == null || !_safeId.hasMatch(videoId)) return null;
    final dir = Directory('${root.path}${Platform.pathSeparator}$videoId');
    if (create && !dir.existsSync()) {
      try {
        dir.createSync(recursive: true);
      } catch (_) {
        return null;
      }
    }
    return dir;
  }

  static File? _file(String videoId, int index, {bool create = false}) {
    final dir = _videoDir(videoId, create: create);
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}$index.enc');
  }

  static Uint8List? read(String videoId, int index) {
    try {
      final f = _file(videoId, index);
      if (f == null || !f.existsSync()) return null;
      return f.readAsBytesSync();
    } catch (_) {
      return null;
    }
  }

  static void write(String videoId, int index, Uint8List cipher) {
    try {
      final f = _file(videoId, index, create: true);
      if (f == null) return;
      final tmp = File('${f.path}.tmp');
      tmp.writeAsBytesSync(cipher, flush: true);
      tmp.renameSync(f.path);
    } catch (_) {}
  }

  static int count(String videoId, int chunks) {
    final dir = _videoDir(videoId);
    if (dir == null || !dir.existsSync()) return 0;
    var n = 0;
    for (var i = 0; i < chunks; i++) {
      if (File('${dir.path}${Platform.pathSeparator}$i.enc').existsSync()) n++;
    }
    return n;
  }

  static void touch(String videoId) {
    final dir = _videoDir(videoId, create: true);
    if (dir == null) return;
    try {
      File('${dir.path}${Platform.pathSeparator}.used')
          .writeAsStringSync('${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {}
    _evict(keep: videoId);
  }

  static void forget(String videoId) {
    final dir = _videoDir(videoId);
    try {
      if (dir != null && dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  static void _evict({required String keep}) {
    final root = KagiStorage.cipherDirectory();
    if (root == null) return;
    try {
      final dirs = root.listSync().whereType<Directory>().toList();
      final sizes = <Directory, int>{};
      final used = <Directory, int>{};
      var total = 0;
      for (final d in dirs) {
        var bytes = 0;
        for (final f in d.listSync().whereType<File>()) {
          bytes += f.lengthSync();
        }
        sizes[d] = bytes;
        total += bytes;
        final mark = File('${d.path}${Platform.pathSeparator}.used');
        used[d] = mark.existsSync()
            ? int.tryParse(mark.readAsStringSync()) ?? 0
            : 0;
      }
      if (total <= cipherLimitBytes) return;
      dirs.sort((a, b) => used[a]!.compareTo(used[b]!));
      for (final d in dirs) {
        if (total <= cipherLimitBytes) break;
        if (d.path.endsWith('${Platform.pathSeparator}$keep')) continue;
        d.deleteSync(recursive: true);
        total -= sizes[d]!;
      }
    } catch (_) {}
  }
}

library;

import 'api.dart';
import 'crypto.dart' as c;
import 'storage.dart';

const String _cacheKey = 'records';

class Note {
  Note({
    this.id = '',
    this.title = '',
    this.body = '',
    this.color = 0,
    this.pinned = false,
    this.updatedAt = 0,
    this.createdAt = 0,
  });

  String id;
  String title;
  String body;
  int color;
  bool pinned;
  int updatedAt;
  int createdAt;

  bool get isNew => id.isEmpty;

  factory Note.fromPlain(
    Map<String, dynamic> plain,
    Map<String, dynamic> meta,
  ) => Note(
    id: meta['id'] as String,
    title: (plain['title'] as String?) ?? '',
    body: (plain['body'] as String?) ?? '',
    color: (plain['color'] as num?)?.toInt() ?? 0,
    pinned: plain['pinned'] == true,
    updatedAt: (meta['updatedAt'] as num?)?.toInt() ?? 0,
    createdAt: (meta['createdAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toPlain() => {
    'title': title,
    'body': body,
    'color': color,
    'pinned': pinned,
  };

  Note copy() => Note(
    id: id,
    title: title,
    body: body,
    color: color,
    pinned: pinned,
    updatedAt: updatedAt,
    createdAt: createdAt,
  );
}

class Event {
  Event({
    this.id = '',
    this.title = '',
    required this.date,
    this.allDay = true,
    this.startMin,
    this.endMin,
    this.memo = '',
    this.color = 0,
    this.updatedAt = 0,
    this.createdAt = 0,
  });

  String id;
  String title;
  String date;
  bool allDay;
  int? startMin;
  int? endMin;
  String memo;
  int color;
  int updatedAt;
  int createdAt;

  bool get isNew => id.isEmpty;

  factory Event.fromPlain(
    Map<String, dynamic> plain,
    Map<String, dynamic> meta,
  ) => Event(
    id: meta['id'] as String,
    title: (plain['title'] as String?) ?? '',
    date: (plain['date'] as String?) ?? '',
    allDay: plain['allDay'] != false,
    startMin: (plain['startMin'] as num?)?.toInt(),
    endMin: (plain['endMin'] as num?)?.toInt(),
    memo: (plain['memo'] as String?) ?? '',
    color: (plain['color'] as num?)?.toInt() ?? 0,
    updatedAt: (meta['updatedAt'] as num?)?.toInt() ?? 0,
    createdAt: (meta['createdAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toPlain() => {
    'title': title,
    'date': date,
    'allDay': allDay,
    'startMin': startMin,
    'endMin': endMin,
    'memo': memo,
    'color': color,
  };

  Event copy() => Event(
    id: id,
    title: title,
    date: date,
    allDay: allDay,
    startMin: startMin,
    endMin: endMin,
    memo: memo,
    color: color,
    updatedAt: updatedAt,
    createdAt: createdAt,
  );
}

class VaultContents {
  const VaultContents({
    required this.notes,
    required this.events,
    required this.offline,
    required this.broken,
  });

  final List<Note> notes;
  final List<Event> events;

  final bool offline;

  final int broken;
}

class Vault {
  const Vault._();

  static Future<VaultContents> loadAll(List<int> dek) async {
    Map<String, dynamic>? payload;
    var offline = false;
    try {
      payload = await api.get(
        '/api/records',
        timeout: const Duration(seconds: 20),
      );
      await KagiStorage.writeCache(_cacheKey, payload);
    } catch (err) {
      payload = await KagiStorage.readCache(_cacheKey);
      if (payload == null) rethrow;
      offline = true;
    }

    final notes = <Note>[];
    final events = <Event>[];
    var broken = 0;

    for (final raw in (payload['items'] as List? ?? const [])) {
      final item = (raw as Map).cast<String, dynamic>();
      if (item['deleted'] == true) continue;
      Map<String, dynamic> plain;
      try {
        plain = await c.openJson(dek, c.Sealed.fromJson(item));
      } catch (_) {
        broken++;
        continue;
      }
      if (item['type'] == 'event') {
        events.add(Event.fromPlain(plain, item));
      } else {
        notes.add(Note.fromPlain(plain, item));
      }
    }

    notes.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    events.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return (a.startMin ?? 0).compareTo(b.startMin ?? 0);
    });

    return VaultContents(
      notes: notes,
      events: events,
      offline: offline,
      broken: broken,
    );
  }

  static Future<Map<String, dynamic>> _save(
    List<int> dek,
    String type,
    String id,
    Map<String, dynamic> plain,
  ) async {
    final sealed = await c.sealJson(dek, plain);
    final res = await api.put('/api/records/$id', {
      'type': type,
      'iv': sealed.iv,
      'ct': sealed.ct,
    }, timeout: const Duration(seconds: 20));
    return (res['item'] as Map).cast<String, dynamic>();
  }

  static Future<Note> saveNote(List<int> dek, Note note) async {
    final id = note.id.isEmpty ? c.newId() : note.id;
    final item = await _save(dek, 'note', id, note.toPlain());
    return note
      ..id = id
      ..updatedAt = (item['updatedAt'] as num?)?.toInt() ?? 0
      ..createdAt = (item['createdAt'] as num?)?.toInt() ?? 0;
  }

  static Future<Event> saveEvent(List<int> dek, Event event) async {
    final id = event.id.isEmpty ? c.newId() : event.id;
    final item = await _save(dek, 'event', id, event.toPlain());
    return event
      ..id = id
      ..updatedAt = (item['updatedAt'] as num?)?.toInt() ?? 0
      ..createdAt = (item['createdAt'] as num?)?.toInt() ?? 0;
  }

  static Future<void> remove(String id) =>
      api.delete('/api/records/$id', timeout: const Duration(seconds: 20));

  static Map<String, List<Event>> groupByDate(List<Event> events) {
    final map = <String, List<Event>>{};
    for (final e in events) {
      if (e.date.isEmpty) continue;
      map.putIfAbsent(e.date, () => []).add(e);
    }
    for (final list in map.values) {
      list.sort((a, b) {
        if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
        return (a.startMin ?? 0).compareTo(b.startMin ?? 0);
      });
    }
    return map;
  }

  static List<Note> search(List<Note> notes, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return notes;
    return notes
        .where(
          (n) =>
              n.title.toLowerCase().contains(q) ||
              n.body.toLowerCase().contains(q),
        )
        .toList();
  }
}

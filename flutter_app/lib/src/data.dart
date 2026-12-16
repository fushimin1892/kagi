library;

import 'package:flutter/widgets.dart';

import 'media.dart';
import 'session.dart';
import 'vault.dart';

class DataController extends ChangeNotifier {
  DataController(this._dek) {
    reload();
  }

  final List<int> _dek;

  List<Note> notes = const [];
  List<Event> events = const [];
  List<StoredVideo> videos = const [];
  Map<String, List<Event>> eventsByDate = const {};

  bool loading = true;
  bool offline = false;
  String? error;
  int _reloadVersion = 0;

  Future<void> reload() async {
    if (_disposed) return;
    final version = ++_reloadVersion;
    error = null;
    try {
      final records = await Vault.loadAll(_dek);
      if (_disposed || version != _reloadVersion) return;
      notes = records.notes;
      events = records.events;
      eventsByDate = Vault.groupByDate(records.events);

      var videoOffline = false;
      try {
        final list = await Media.listVideos(_dek);
        if (_disposed || version != _reloadVersion) return;
        videos = list.items;
        videoOffline = list.offline;
        if (!list.offline) fillThumbnails();
      } catch (_) {
        if (_disposed || version != _reloadVersion) return;
        videos = const [];
        videoOffline = true;
      }
      offline = records.offline || videoOffline;
    } catch (err) {
      if (!_disposed && version == _reloadVersion) error = '$err';
    } finally {
      if (!_disposed && version == _reloadVersion) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<Note> saveNote(Note note) async {
    final saved = await Vault.saveNote(_dek, note);
    if (_disposed) return saved;
    final next = notes.where((n) => n.id != saved.id).toList()..add(saved);
    next.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    notes = next;
    notifyListeners();
    return saved;
  }

  Future<void> removeNote(String id) async {
    await Vault.remove(id);
    if (_disposed) return;
    notes = notes.where((n) => n.id != id).toList();
    notifyListeners();
  }

  Future<Event> saveEvent(Event event) async {
    final saved = await Vault.saveEvent(_dek, event);
    if (_disposed) return saved;
    final next = events.where((e) => e.id != saved.id).toList()..add(saved);
    next.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return (a.startMin ?? 0).compareTo(b.startMin ?? 0);
    });
    events = next;
    eventsByDate = Vault.groupByDate(next);
    notifyListeners();
    return saved;
  }

  Future<void> removeEvent(String id) async {
    await Vault.remove(id);
    if (_disposed) return;
    events = events.where((e) => e.id != id).toList();
    eventsByDate = Vault.groupByDate(events);
    notifyListeners();
  }

  void addVideo(StoredVideo video) {
    if (_disposed) return;
    videos = [video, ...videos.where((v) => v.id != video.id)];
    notifyListeners();
  }

  Future<void> removeVideo(StoredVideo video) async {
    await Media.removeVideo(video);
    if (_disposed) return;
    videos = videos.where((v) => v.id != video.id).toList();
    notifyListeners();
  }

  Future<void> refreshVideos() async {
    final list = await Media.listVideos(_dek);
    if (_disposed) return;
    videos = list.items;
    notifyListeners();
    if (!list.offline) fillThumbnails();
  }

  bool _filling = false;
  bool _disposed = false;

  final Set<String> _thumbTried = {};

  Future<void> fillThumbnails() async {
    if (_filling) return;
    _filling = true;
    try {
      while (!_disposed) {
        final next = videos
            .where(
              (v) =>
                  v.readable &&
                  v.thumbnail == null &&
                  !_thumbTried.contains(v.id),
            )
            .firstOrNull;
        if (next == null) break;
        _thumbTried.add(next.id);
        try {
          final jpeg = await Media.makeThumbnailFor(next, _dek);
          if (jpeg == null || _disposed) continue;
          await Media.saveThumbnail(_dek, next, jpeg);
          if (_disposed) return;
          videos = [
            for (final v in videos) v.id == next.id ? v.withThumbnail(jpeg) : v,
          ];
          notifyListeners();
        } catch (_) {}
      }
    } finally {
      _filling = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reloadVersion++;
    notes = const [];
    events = const [];
    videos = const [];
    eventsByDate = const {};
    _thumbTried.clear();
    super.dispose();
  }
}

class DataScope extends InheritedNotifier<DataController> {
  const DataScope({super.key, super.notifier, required super.child});

  static DataController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<DataScope>();
    assert(scope?.notifier != null, 'DataScope の外で of() が呼ばれました');
    return scope!.notifier!;
  }
}

class DataProvider extends StatefulWidget {
  const DataProvider({super.key, required this.child});

  final Widget child;

  @override
  State<DataProvider> createState() => _DataProviderState();
}

class _DataProviderState extends State<DataProvider> {
  DataController? _controller;
  List<int>? _forKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dek = SessionScope.of(context).dek;
    if (dek == null) {
      _replace(null);
      _forKey = null;
      return;
    }
    if (_controller == null || !identical(_forKey, dek)) {
      _replace(DataController(dek));
      _forKey = dek;
    }
  }

  void _replace(DataController? next) {
    final old = _controller;
    _controller = next;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DataScope(notifier: _controller, child: widget.child);
  }
}

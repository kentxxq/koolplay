import 'library.dart';

class PlayQueue {
  List<Song> items = [];
  int index = 0, mode = 0;
  Song? get current => items.elementAtOrNull(index);
  List<String> _normal = [];
  List<String>? _previous, _next;
  List<String> get _urls => items.map((s) => s.url).toList();

  List snapshot(int millis) => [
    items,
    index,
    millis,
    mode,
    _normal,
    _previous,
    _next,
  ];

  void restore(List? data) {
    items = [for (final row in data?[0] ?? []) Song.from(row)];
    index = data?[1] ?? 0;
    mode = data?[3] ?? 0;
    _normal = data != null && data.length > 4
        ? List<String>.from(data[4])
        : _urls;
    _previous = data != null && data.length > 5 && data[5] != null
        ? List<String>.from(data[5])
        : null;
    _next = data != null && data.length > 6 && data[6] != null
        ? List<String>.from(data[6])
        : null;
  }

  void _order(List<String> urls) {
    final byUrl = {for (final s in items) s.url: s};
    items = [for (final url in urls) byUrl[url]!];
  }

  void replace(Iterable<Song> songs, String url) {
    items = {
      for (final s in songs)
        if (!s.folder) s.url: s,
    }.values.toList();
    index = items.indexWhere((s) => s.url == url);
    if (index < 0) index = 0;
    _normal = [];
    _previous = _next = null;
    if (mode == 2 && items.isNotEmpty) _shuffle();
  }

  void _shuffle() {
    _normal = _urls;
    final s = items.removeAt(index);
    items.shuffle();
    items.insert(0, s);
    index = 0;
  }

  void cycle() {
    mode = (mode + 1) % 3;
    _previous = _next = null;
    if (items.isEmpty) return;
    if (mode == 2) _shuffle();
    if (mode == 0 && _normal.isNotEmpty) {
      final url = current!.url;
      _order(_normal);
      index = _normal.indexOf(url);
      _normal = [];
    }
  }

  // 提前确定下一轮的顺序，保证预加载与实际切歌一致。
  List<String> get _upcoming {
    if (_next != null) return _next!;
    final urls = _urls..shuffle();
    if (urls.first == current!.url) urls.add(urls.removeAt(0));
    return _next = urls;
  }

  Song? get upcoming {
    if (items.length < 2 || mode == 1) return null;
    if (index + 1 < items.length) return items[index + 1];
    if (mode != 2) return items.first;
    final url = _upcoming.first;
    return items.firstWhere((s) => s.url == url);
  }

  void step(int delta, {bool auto = false}) {
    if (items.isEmpty || (auto && mode == 1)) return;
    if (mode == 2 && items.length > 1) {
      if (delta > 0 && index == items.length - 1) {
        _previous = _urls;
        _order(_upcoming);
        _next = null;
      } else if (delta < 0 && index == 0 && _previous != null) {
        _next = _urls;
        _order(_previous!);
        _previous = null;
      }
    }
    index = (index + delta) % items.length;
  }

  void _edited(String? url) {
    _previous = _next = null;
    if (url != null) index = items.indexWhere((s) => s.url == url);
    if (items.isEmpty || index >= items.length) index = 0;
  }

  void enqueue(Iterable<Song> songs, {required bool next}) {
    final url = current?.url;
    final batch = {
      for (final s in songs)
        if (!s.folder && s.url != url) s.url: s,
    };
    if (batch.isEmpty) return;
    items.removeWhere((s) => batch.containsKey(s.url));
    final at = next ? items.indexWhere((s) => s.url == url) + 1 : items.length;
    items.insertAll(at, batch.values);
    if (mode == 2) {
      _normal.removeWhere(batch.containsKey);
      _normal.insertAll(
        next ? _normal.indexOf(url ?? '') + 1 : _normal.length,
        batch.keys,
      );
    }
    _edited(url);
  }

  void move(int from, int to) {
    if (from == to) return;
    final url = current?.url;
    items.insert(to, items.removeAt(from));
    _edited(url);
  }

  void remove(String url) {
    final old = current?.url;
    items.removeWhere((s) => s.url == url);
    _normal.remove(url);
    _edited(old == url ? null : old);
  }
}

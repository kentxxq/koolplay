import 'library.dart';

enum MixSort {
  title('歌名'),
  artist('歌手'),
  album('专辑'),
  duration('时长'),
  reverse('反转顺序');

  final String label;
  const MixSort(this.label);
}

class Mix {
  String name;
  final List<String> urls;
  Mix(this.name, this.urls);
}

class Listen {
  final DateTime at;
  final int count;
  Listen(this.at, this.count);
}

class MyMusic {
  MyMusic(this.changed);
  final void Function() changed;
  final favorites = <String>{};
  final mixes = <Mix>[];
  final history = <String, Listen>{};
  final _songs = <String, Song>{};
  Set<String> get references => {
    ...favorites,
    for (final m in mixes) ...m.urls,
  };
  Map<String, dynamic> snapshot() => {
    'favorites': favorites.toList(),
    'mixes': [
      for (final m in mixes) [m.name, List.of(m.urls)],
    ],
    'songs': [for (final s in _songs.values) s.toJson()],
    'history': {
      for (final e in history.entries)
        e.key: [e.value.at.millisecondsSinceEpoch, e.value.count],
    },
  };
  void restore(Map data) {
    _songs.clear();
    favorites.clear();
    mixes.clear();
    history.clear();
    for (final row in data['songs']) {
      final song = Song.from(row);
      _songs[song.url] = song;
    }
    favorites.addAll(List<String>.from(data['favorites']));
    for (final row in data['mixes']) {
      mixes.add(Mix(row[0], List<String>.from(row[1])));
    }
    (data['history'] as Map).forEach((k, v) {
      history[k] = Listen(DateTime.fromMillisecondsSinceEpoch(v[0]), v[1]);
    });
    if (!references.every(_songs.containsKey)) throw const FormatException();
  }

  void merge(MyMusic other) {
    for (final e in other._songs.entries) {
      _songs.putIfAbsent(e.key, () => e.value);
    }
    favorites.addAll(other.favorites);
    for (final incoming in other.mixes) {
      final existing = mixes
          .where((m) => m.name.toLowerCase() == incoming.name.toLowerCase())
          .firstOrNull;
      if (existing == null) {
        mixes.add(Mix(incoming.name, List.of(incoming.urls)));
      } else {
        final seen = existing.urls.toSet();
        existing.urls.addAll(incoming.urls.where(seen.add));
      }
    }
    for (final e in other.history.entries) {
      final prev = history[e.key], next = e.value;
      history[e.key] = prev == null
          ? next
          : Listen(
              prev.at.isAfter(next.at) ? prev.at : next.at,
              prev.count > next.count ? prev.count : next.count,
            );
    }
  }

  /// 合并同一 URL 的歌曲信息，避免裸 WebDAV 条目覆盖已解析的标签和时长。
  Song _merge(Song? prev, Song next) {
    if (prev == null) return next;
    final sameVersion =
        next.version.isEmpty ||
        prev.version.isEmpty ||
        prev.version == next.version;
    final merged = Song(
      next.url,
      version: next.version.isNotEmpty ? next.version : prev.version,
      folder: next.folder,
      bytes: next.bytes > 0 ? next.bytes : prev.bytes,
      title: next.title.isNotEmpty
          ? next.title
          : (sameVersion ? prev.title : ''),
      artist: next.artist.isNotEmpty
          ? next.artist
          : (sameVersion ? prev.artist : ''),
      album: next.album.isNotEmpty
          ? next.album
          : (sameVersion ? prev.album : ''),
      seconds: next.seconds > 0
          ? next.seconds
          : (sameVersion ? prev.seconds : 0),
    );
    merged.lyricUrl = next.lyricUrl ?? prev.lyricUrl;
    merged.lyricVersion = next.lyricUrl != null
        ? next.lyricVersion
        : prev.lyricVersion;
    return merged;
  }

  Song _store(Song song) => _songs[song.url] = _merge(_songs[song.url], song);

  List<Song> tracks(Iterable<String> urls) => [
    for (final url in urls) ?_songs[url],
  ];
  List<Song> get liked => tracks(favorites.toList().reversed);
  void _notify() {
    final keep = references;
    _songs.removeWhere(
      (url, _) => !history.containsKey(url) && !keep.contains(url),
    );
    changed();
  }

  int setLiked(Iterable<Song> songs, bool value) {
    var count = 0;
    for (final song in songs.where((s) => !s.folder)) {
      if (value) {
        _store(song);
        if (favorites.add(song.url)) count++;
      } else {
        if (favorites.remove(song.url)) count++;
      }
    }
    _notify();
    return count;
  }

  String? validate(String name, [Mix? except]) {
    name = name.trim();
    if (name.isEmpty) return '请输入歌单名称';
    if (mixes.any(
      (m) => m != except && m.name.toLowerCase() == name.toLowerCase(),
    )) {
      return '这个歌单已存在';
    }
    return null;
  }

  Mix create(String name, [Iterable<Song> songs = const []]) {
    if (validate(name) != null) throw ArgumentError(name);
    final m = Mix(name.trim(), []);
    mixes.insert(0, m);
    add(m, songs);
    return m;
  }

  void rename(Mix m, String name) {
    if (validate(name, m) != null) throw ArgumentError(name);
    m.name = name.trim();
    _notify();
  }

  int add(Mix m, Iterable<Song> songs) {
    final seen = m.urls.toSet();
    final before = m.urls.length;
    for (final song in songs) {
      if (song.folder) continue;
      _store(song);
      if (!seen.add(song.url)) continue;
      m.urls.add(song.url);
    }
    _notify();
    return m.urls.length - before;
  }

  void remove(Mix m, String url) {
    if (m.urls.remove(url)) _notify();
  }

  int removeMany(Mix m, Iterable<String> urls) {
    final targets = urls.toSet();
    final before = m.urls.length;
    m.urls.removeWhere(targets.contains);
    final removed = before - m.urls.length;
    if (removed > 0) _notify();
    return removed;
  }

  void delete(Mix m) {
    if (mixes.remove(m)) _notify();
  }

  void sortMix(Mix m, MixSort by) {
    if (by == MixSort.reverse) {
      m.urls.setAll(0, m.urls.reversed.toList());
    } else {
      final positions = {for (final (i, url) in m.urls.indexed) url: i};
      String key(Song s) => (switch (by) {
        MixSort.artist => s.artist,
        MixSort.album => s.album,
        _ => s.label,
      }).trim().toLowerCase();
      m.urls.sort((a, b) {
        final x = _songs[a]!, y = _songs[b]!;
        final left = key(x), right = key(y);
        final cmp = by == MixSort.duration
            ? (x.seconds == 0 ? 1 << 32 : x.seconds).compareTo(
                y.seconds == 0 ? 1 << 32 : y.seconds,
              )
            : left.isEmpty != right.isEmpty
            ? (left.isEmpty ? 1 : -1)
            : left.compareTo(right);
        return cmp != 0 ? cmp : positions[a]!.compareTo(positions[b]!);
      });
    }
    _notify();
  }

  void reorder(Mix m, int from, int to) {
    if (from == to ||
        from < 0 ||
        from >= m.urls.length ||
        to < 0 ||
        to >= m.urls.length) {
      return;
    }
    final url = m.urls.removeAt(from);
    m.urls.insert(to, url);
    _notify();
  }

  void record(Song song, {DateTime? now}) {
    final url = song.url;
    final at = now ?? DateTime.now();
    final plays = (history.remove(url)?.count ?? 0) + 1;
    history[url] = Listen(at, plays);
    _store(song);
    changed();
  }

  void updateTags(Song song) {
    if (!_songs.containsKey(song.url)) return;
    _store(song);
    changed();
  }
}

class PlayCounter {
  int? generation;
  bool observe(int id, Duration position, {required bool playing}) {
    if (!playing || id == generation || position <= Duration.zero) return false;
    generation = id;
    return true;
  }
}

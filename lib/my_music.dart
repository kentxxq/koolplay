import 'dart:async';
import 'dart:convert';
import 'package:drift/drift.dart' show Variable;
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
  List<Object> toJson() => [name, urls];
}

class Listen {
  final DateTime at;
  final int count;
  Listen(this.at, this.count);
}

/// 每个 WebDAV 根目录和用户有独立的收藏、歌单及播放记录。
class MyMusic {
  final Store db;
  final String account;
  final void Function() changed;
  final void Function() failed;
  MyMusic(this.db, this.account, this.changed, this.failed);
  final favorites = <String>{};
  final mixes = <Mix>[];
  final history = <String, Listen>{};
  final _songs = <String, Song>{};
  String get _key => 'personal:$account';
  Future<void> _pending = Future.value();
  Future<void> flush() => _pending;
  void _write(Future<void> Function() write) {
    _pending = _pending.then((_) => write()).catchError((Object _) {
      failed();
    });
  }

  Future<void> init() async {
    await db.customStatement(
      '''CREATE TABLE IF NOT EXISTS play_history(
      account TEXT NOT NULL, url TEXT NOT NULL, track TEXT NOT NULL,
      played_at INTEGER NOT NULL, plays INTEGER NOT NULL, PRIMARY KEY(account,url))''',
    );
    final state = await db.read(_key);
    if (state is Map) {
      for (final row in (state['songs'] as List? ?? const [])) {
        final song = Song.from(row);
        _songs[song.url] = song;
      }
      favorites.addAll(
        List<String>.from(state['favorites'] as List? ?? const []),
      );
      for (final row in (state['mixes'] as List? ?? const [])) {
        mixes.add(Mix(row[0], List<String>.from(row[1])));
      }
    }
    final rows = await db
        .customSelect(
          'SELECT * FROM play_history WHERE account=? ORDER BY played_at ASC',
          variables: [Variable(account)],
        )
        .get();
    for (final row in rows) {
      final song = Song.from(jsonDecode(row.read<String>('track')));
      _songs[song.url] = _merge(_songs[song.url], song);
      history[song.url] = Listen(
        DateTime.fromMillisecondsSinceEpoch(row.read<int>('played_at')),
        row.read<int>('plays'),
      );
    }
    favorites.removeWhere((url) => !_songs.containsKey(url));
    for (final m in mixes) {
      m.urls.removeWhere((url) => !_songs.containsKey(url));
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
  List<Song> recent({bool byCount = false}) {
    final rows = tracks(history.keys.toList().reversed);
    if (byCount) {
      rows.sort((a, b) {
        final x = history[a.url]!, y = history[b.url]!;
        return y.count == x.count
            ? y.at.compareTo(x.at)
            : y.count.compareTo(x.count);
      });
    }
    return rows;
  }

  bool _saved(String url) =>
      favorites.contains(url) || mixes.any((m) => m.urls.contains(url));
  void _save() {
    final urls = {...favorites, for (final m in mixes) ...m.urls};
    _songs.removeWhere(
      (url, _) => !history.containsKey(url) && !urls.contains(url),
    );
    final snapshot = jsonEncode({
      'favorites': favorites.toList(),
      'mixes': mixes,
      'songs': tracks(urls),
    });
    _write(
      () => db.customStatement('INSERT OR REPLACE INTO state VALUES (?,?)', [
        _key,
        snapshot,
      ]),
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
    _save();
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
    _save();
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
    _save();
    return m.urls.length - before;
  }

  void remove(Mix m, String url) {
    if (m.urls.remove(url)) _save();
  }

  int removeMany(Mix m, Iterable<String> urls) {
    final targets = urls.toSet();
    final before = m.urls.length;
    m.urls.removeWhere(targets.contains);
    final removed = before - m.urls.length;
    if (removed > 0) _save();
    return removed;
  }

  void delete(Mix m) {
    if (mixes.remove(m)) _save();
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
    _save();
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
    _save();
  }

  void record(Song song, {DateTime? now}) {
    final url = song.url;
    final at = now ?? DateTime.now();
    final plays = (history.remove(url)?.count ?? 0) + 1;
    history[url] = Listen(at, plays);
    final merged = _store(song);
    final json = jsonEncode(merged);
    _write(
      () => db.customStatement(
        'INSERT OR REPLACE INTO play_history VALUES(?,?,?,?,?)',
        [account, url, json, at.millisecondsSinceEpoch, plays],
      ),
    );
    if (_saved(url)) {
      _save();
    } else {
      changed();
    }
  }

  void updateTags(Song song) {
    if (!_songs.containsKey(song.url)) return;
    final merged = _store(song);
    if (history.containsKey(song.url)) {
      final json = jsonEncode(merged);
      _write(
        () => db.customStatement(
          'UPDATE play_history SET track=? WHERE account=? AND url=?',
          [json, account, song.url],
        ),
      );
    }
    if (_saved(song.url)) {
      _save();
    } else {
      changed();
    }
  }

  /// 浏览 WebDAV 目录后批量同步个人库中已存在歌曲的最新歌词和版本信息。
  void syncRemote(Iterable<Song> songs) {
    var savedDirty = false;
    var anyChanged = false;
    for (final song in songs) {
      if (song.folder || !_songs.containsKey(song.url)) continue;
      final prev = _songs[song.url]!;
      final next = _merge(prev, song);
      // 保留远端最新的 lyricUrl（即使远端移除了歌词文件）
      next.lyricUrl = song.lyricUrl;
      next.lyricVersion = song.lyricVersion;
      if (jsonEncode(prev) == jsonEncode(next)) continue;
      _songs[song.url] = next;
      anyChanged = true;
      if (history.containsKey(song.url)) {
        final json = jsonEncode(next);
        _write(
          () => db.customStatement(
            'UPDATE play_history SET track=? WHERE account=? AND url=?',
            [json, account, song.url],
          ),
        );
      }
      if (_saved(song.url)) savedDirty = true;
    }
    if (savedDirty) {
      _save();
    } else if (anyChanged) {
      changed();
    }
  }

  void forget([String? url]) {
    if (url == null) {
      history.clear();
      _write(
        () => db.customStatement('DELETE FROM play_history WHERE account=?', [
          account,
        ]),
      );
    } else {
      history.remove(url);
      _write(
        () => db.customStatement(
          'DELETE FROM play_history WHERE account=? AND url=?',
          [account, url],
        ),
      );
    }
    _songs.removeWhere((k, _) => !history.containsKey(k) && !_saved(k));
    changed();
  }

  int forgetMany(Iterable<String> urls) {
    final removed = <String>[];
    for (final url in urls.toSet()) {
      if (history.remove(url) != null) removed.add(url);
    }
    if (removed.isEmpty) return 0;
    for (final url in removed) {
      _write(
        () => db.customStatement(
          'DELETE FROM play_history WHERE account=? AND url=?',
          [account, url],
        ),
      );
    }
    _songs.removeWhere((k, _) => !history.containsKey(k) && !_saved(k));
    changed();
    return removed.length;
  }
}

/// 以一次打开音频为单位，只有播放进度实际前进才记录。
class PlayCounter {
  int? generation;
  bool observe(int id, Duration position, {required bool playing}) {
    if (!playing || id == generation || position <= Duration.zero) return false;
    generation = id;
    return true;
  }
}

import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'library.dart';
import 'my_music.dart';

class MusicSource {
  String name;
  final SourceClient connection;
  bool get remote => connection is MediaServer;
  List<Song> index = [];
  MusicSource(this.name, this.connection);
  String get id => connection.id;
  List toJson() => [
    name,
    connection.root.toString(),
    connection.user,
    if (remote) connection.type.name,
  ];
  Future<List<Song>> list(String url) async {
    final rows = await connection.list(url);
    return [
      for (final s in rows)
        if (!Uri.parse(s.url).pathSegments.contains('koolplay-lib'))
          s.scoped(id),
    ];
  }

  Future<void> scan() async {
    if (remote) throw StateError("媒体服务器使用在线查询");
    final todo = [connection.root.toString()];
    final seen = <String>{};
    final songs = <String, Song>{};
    while (todo.isNotEmpty) {
      final url = todo.removeLast();
      if (!seen.add(url)) continue;
      for (final s in await list(url)) {
        if (s.folder) {
          todo.add(s.original);
        } else {
          songs[s.url] = s;
        }
      }
    }
    index = songs.values.toList();
  }
}

// 清单一次提交，避免歌单、收藏与文件引用分开更新。
class Vault {
  final Store db;
  final Directory dir;
  final Dav? cloud;
  final Map<String, MusicSource> sources = {};
  final objects = <String, String>{};
  final pending = <String, List<String>>{};
  final MyMusic music;
  List? queue;
  String? etag;
  bool offline = false;
  String get id => cloud?.id ?? 'local';
  Vault(this.db, this.dir, this.cloud, void Function() changed)
    : music = MyMusic(changed);

  String url(String name) => cloud!.root.resolve(name).toString();
  File file(String name) => File('${dir.path}/$name');
  String audio(Song s) => '${objects[s.url]}.${s.format.toLowerCase()}';
  List<String> names(Song s) => [
    audio(s),
    '${objects[s.url]}.lyrics',
    '${objects[s.url]}.jpg',
  ];
  SourceClient source(Song s) => sources[s.sourceId]!.connection;

  // 播放进度频繁刷新界面，只有查询或数据发生变化时才重新遍历索引。
  String? _lastQuery;
  List<Song> _results = [];
  List<Song> search(String query) {
    final key = query.trim().toLowerCase();
    if (_lastQuery == key) return _results;
    _lastQuery = key;
    final result = <String, Song>{};
    for (final src in sources.values) {
      for (final song in src.index) {
        result[song.url] = song;
      }
    }
    for (final song in music.tracks(music.references)) {
      result[song.url] = song;
    }
    return _results = result.values
        .where(
          (s) => [
            s.name,
            s.title,
            s.artist,
            s.album,
          ].any((v) => v.toLowerCase().contains(key)),
        )
        .toList();
  }

  Future<Response<T>> request<T>(
    String method,
    String name, {
    Object? data,
    Map<String, dynamic> headers = const {},
    ResponseType type = ResponseType.plain,
    Set<int> allow = const {},
  }) {
    final path = url(name);
    return cloud!.client.request<T>(
      path,
      data: data,
      options: Options(
        method: method,
        responseType: type,
        headers: {...cloud!.headers(path), ...headers},
        validateStatus: (n) =>
            n != null && ((n >= 200 && n < 300) || allow.contains(n)),
      ),
    );
  }

  Future<void> checkWritable() async {
    final probe =
        '${hash(DateTime.now().microsecondsSinceEpoch.toString())}.probe';
    await request<String>(
      'PUT',
      probe,
      data: '1',
      headers: {'If-None-Match': '*'},
    );
    await request<String>('DELETE', probe);
  }

  Future<void> open(
    Future<String?> Function(String) password, {
    bool allowOffline = false,
  }) async {
    await dir.create(recursive: true);
    Map data;
    if (cloud == null) {
      final f = file('library.json');
      data = await f.exists() ? jsonDecode(await f.readAsString()) : manifest();
    } else {
      try {
        var res = await request<String>('GET', 'library.json', allow: {404});
        if (res.statusCode == 404) {
          await request<String>('MKCOL', '', allow: {405, 409});
          await request<String>(
            'PUT',
            'library.json',
            data: jsonEncode(manifest()),
            headers: {'If-None-Match': '*', 'Content-Type': 'application/json'},
          );
          res = await request<String>('GET', 'library.json');
        }
        data = jsonDecode(res.data!);
        etag = res.headers.value('etag');
        if (etag == null || etag!.startsWith('W/')) {
          throw const FormatException('需要支持强 ETag 的 WebDAV');
        }
        await db.save('mirror:$id', data);
      } on DioException {
        final mirror = await db.read('mirror:$id');
        if (!allowOffline || mirror == null) rethrow;
        data = mirror;
        offline = true;
      }
    }
    if (data['schema'] != 1) throw const FormatException();
    music.restore(data['music']);
    objects.addAll(Map<String, String>.from(data['objects']));
    if (objects.length != music.references.length) {
      throw const FormatException();
    }
    for (final s in music.tracks(music.references)) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(objects[s.url] ?? '') ||
          !validFormat(s)) {
        throw const FormatException();
      }
    }
    queue = data['queue'];
    for (final row in data['sources']) {
      final type = row.length == 3
          ? SourceType.webdav
          : SourceType.values.byName(row[3]);
      final key = type.identity(row[1], row[2]);
      final src = MusicSource(
        row[0],
        type.connect(row[1], row[2], await password(key) ?? ''),
      );
      src.index = [
        for (final r in await db.read('index:${src.id}') ?? []) Song.from(r),
      ];
      sources[src.id] = src;
    }
    final removed = await db.read('pending:$id') as Map? ?? {};
    removed.forEach((k, v) => pending[k] = List<String>.from(v));
    if (!offline) {
      await cleanup(null);
    }
  }

  bool validFormat(Song s) => RegExp(
    r'^(mp3|flac|wav|m4a|aac|ogg|opus|aiff|alac|wma)$',
    caseSensitive: false,
  ).hasMatch(s.format);

  Map<String, dynamic> manifest() => {
    'schema': 1,
    'music': music.snapshot(),
    'objects': {for (final k in music.references) k: objects[k]},
    'queue': queue,
    'sources': sources.values.toList(),
  };

  Future<void> commit({String? playing}) async {
    if (offline) throw StateError('离线');
    _lastQuery = null;
    final refs = music.references;
    if (!refs.every(objects.containsKey)) throw StateError('歌曲尚未入库');
    final unused = objects.keys.where((k) => !refs.contains(k)).toList();
    for (final k in unused) {
      pending['${objects[k]}:$k'] = names(Song(k));
    }
    if (unused.isNotEmpty) await db.save('pending:$id', pending);
    final body = jsonEncode(manifest());
    if (cloud == null) {
      final tmp = file('library.json.part');
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(file('library.json').path);
    } else {
      if (etag == null) throw StateError('缺少版本');
      final expected = etag;
      etag = null;
      final r = await request<String>(
        'PUT',
        'library.json',
        data: body,
        headers: {'If-Match': expected, 'Content-Type': 'application/json'},
      );
      etag = r.headers.value('etag');
      if (etag == null) {
        final fresh = await request<String>('GET', 'library.json');
        if (fresh.data == body) etag = fresh.headers.value('etag');
      }
      await db.save('mirror:$id', jsonDecode(body));
    }
    for (final k in unused) {
      objects.remove(k);
    }
    _lastQuery = null;
    await cleanup(playing);
  }

  Future<void> cleanup(String? playing) async {
    if (pending.isEmpty || !writable) return;
    final live = objects.values.toSet();
    for (final k in pending.keys.toList()) {
      final paths = pending[k];
      if (paths == null) continue;
      if (live.contains(paths.first.split('.').first)) {
        pending.remove(k);
        continue;
      }
      if (playing != null && k.endsWith(':$playing')) continue;
      try {
        for (final name in paths) {
          if (!RegExp(r'^[0-9a-f]{64}\.[a-z0-9]+$').hasMatch(name)) {
            throw const FormatException();
          }
          if (cloud != null) {
            await request<String>('DELETE', name, allow: {404});
          }
          final f = file(name);
          if (await f.exists()) await f.delete();
        }
        pending.remove(k);
      } catch (_) {
        /* 下次打开或保存时重试 */
      }
    }
    await db.save('pending:$id', pending);
  }

  Future<void> download(
    SourceClient dav,
    String path,
    File target, {
    int bytes = 0,
  }) async {
    final r = await dav.audio(path, download: true);
    if (r.statusCode != 200) throw const FormatException();
    await r.data!.stream.cast<List<int>>().pipe(target.openWrite());
    final n = await target.length();
    final length =
        int.tryParse(r.headers.value('content-length') ?? '') ?? bytes;
    if (n == 0 || (length > 0 && n != length) || (bytes > 0 && bytes != n)) {
      throw const FormatException();
    }
  }

  Future<void> put(File input, String name) async {
    if (cloud == null) {
      await input.rename(file(name).path);
    } else {
      await request<String>(
        'PUT',
        name,
        data: input.openRead(),
        headers: {
          'Content-Length': await input.length(),
          'Content-Type': 'application/octet-stream',
          'If-None-Match': '*',
        },
      );
    }
  }

  Future<void> import(Song song, {Vault? from}) async {
    if (objects.containsKey(song.url)) return;
    if (!validFormat(song)) throw const FormatException();
    final key = hash('${song.id}:${DateTime.now().microsecondsSinceEpoch}');
    final temp = await dir.createTemp('import-');
    final audioFile = File('${temp.path}/audio.${song.format.toLowerCase()}');
    final cover = File('${temp.path}/cover');
    final lyrics = File('${temp.path}/lyrics');
    final written = <String>[];
    final ticket = '$key:${song.url}';
    try {
      if (from == null) {
        final dav = source(song);
        await download(dav, song.original, audioFile, bytes: song.bytes);
        if (song.lyricUrl != null) {
          try {
            final raw = await dav.fetchLyric(song.lyricUrl!);
            await lyrics.writeAsString(
              jsonEncode([song.version, song.lyricUrl, song.lyricVersion, raw]),
            );
          } catch (_) {
            /* 外部歌词不可用时尝试内嵌歌词 */
          }
        }
      } else {
        for (final (i, f) in [audioFile, lyrics, cover].indexed) {
          await from.copyPart(song, i, f);
        }
      }
      final length = await audioFile.length();
      if (length == 0 || (song.bytes > 0 && length != song.bytes)) {
        throw const FormatException();
      }
      song.bytes = length;
      final (tagged, embedded) = await metadata(
        song,
        audioFile.path,
        cover.path,
      );
      song.title = tagged.title;
      song.artist = tagged.artist;
      song.album = tagged.album;
      song.seconds = tagged.seconds;
      if (!await lyrics.exists() && embedded != null) {
        await lyrics.writeAsString(
          jsonEncode([song.version, null, '', embedded]),
        );
      }
      for (final (f, ext) in [
        (audioFile, song.format.toLowerCase()),
        (lyrics, 'lyrics'),
        (cover, 'jpg'),
      ]) {
        if (!await f.exists()) continue;
        final name = '$key.$ext';
        written.add(name);
        pending[ticket] = written;
        await db.save('pending:$id', pending);
        await put(f, name);
      }
      objects[song.url] = key;
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<bool> copyPart(Song song, int index, File target) async {
    final name = names(song)[index];
    if (cloud == null) {
      final src = file(name);
      if (index > 0 && !await src.exists()) return false;
      await src.copy(target.path);
    } else {
      try {
        await download(
          cloud!,
          url(name),
          target,
          bytes: index == 0 ? song.bytes : 0,
        );
      } on DioException catch (e) {
        if (index > 0 && e.response?.statusCode == 404) return false;
        rethrow;
      }
    }
    return true;
  }

  Future<bool> containsFile(String name) async {
    if (cloud == null) return file(name).exists();
    final response = await request<String>(
      'HEAD',
      name,
      allow: {404, 405, 501},
    );
    return response.statusCode != 404;
  }

  // 清单中已有歌曲时，只补齐缺失的文件，不覆盖目标库中的版本。
  Future<void> repair(Song song, Vault from) async {
    final target = names(song);
    for (final (i, path) in target.indexed) {
      if (await containsFile(path)) continue;
      final temp = await dir.createTemp('import-');
      try {
        final input = File('${temp.path}/copy');
        if (!await from.copyPart(song, i, input)) continue;
        await put(input, path);
      } finally {
        await temp.delete(recursive: true);
      }
    }
  }

  bool get writable => !offline && (cloud == null || etag != null);

  Future<void> scan(MusicSource source) async {
    await source.scan();
    _lastQuery = null;
    await db.save('index:${source.id}', source.index);
  }

  // 仅在所有对象就绪后提交清单。写入结果未知时，等重新打开库后再清理。
  Future<Set<String>> edit(
    Future<void> Function() action, {
    String? playing,
  }) async {
    if (!writable) throw StateError('音乐库不可写');
    final before = music.snapshot();
    final original = Map.of(objects);
    final initialQueue = queue;
    final initialSources = Map.of(sources);
    try {
      await action();
      await commit(playing: playing);
      return original.keys.toSet().difference(objects.keys.toSet());
    } catch (_) {
      music.restore(before);
      _lastQuery = null;
      objects
        ..clear()
        ..addAll(original);
      queue = initialQueue;
      for (final src in sources.values.where(
        (s) => initialSources[s.id] != s,
      )) {
        src.connection.client.close();
      }
      sources
        ..clear()
        ..addAll(initialSources);
      await cleanup(playing);
      rethrow;
    }
  }

  Future<void> merge(Vault other, void Function(int, int) progress) async {
    await edit(() async {
      final songs = other.music.tracks(other.music.references);
      for (final (i, s) in songs.indexed) {
        progress(i, songs.length);
        if (objects.containsKey(s.url)) {
          await repair(s, other);
        } else {
          await import(Song.from(s.toJson()), from: other);
        }
        progress(i + 1, songs.length);
      }
      music.merge(other.music);
      for (final e in other.sources.entries) {
        sources.putIfAbsent(
          e.key,
          () => MusicSource(
            e.value.name,
            e.value.connection.type.connect(
              e.value.connection.root.toString(),
              e.value.connection.user,
              e.value.connection.password,
            ),
          )..index = e.value.index,
        );
      }
      if (queue == null || (queue![0] as List).isEmpty) {
        queue = other.queue;
      }
    });
  }

  void close() {
    for (final src in sources.values) {
      src.connection.client.close(force: true);
    }
    cloud?.client.close(force: true);
  }
}

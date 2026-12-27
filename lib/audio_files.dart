import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'library.dart';
import 'vault.dart';

(int, int)? rangeFor(String? range, int size) {
  if (range == null) return (0, size);
  final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
  if (m == null) return null;
  final a = int.tryParse(m[1]!), b = int.tryParse(m[2]!);
  final start = a ?? max(0, size - (b ?? 0)),
      end = a == null || b == null ? size : min(size, b + 1);
  return start < end ? (start, end) : null;
}

// 每首歌只保留一个顺序下载任务。播放器可提前读取已落盘的字节。
class AudioFiles {
  final Vault vault;
  AudioFiles(this.vault, this.changed);
  Directory get dir => vault.dir;
  Store get db => vault.db;
  Dav get dav => vault.cloud!;
  bool get local => vault.cloud == null;
  Map<String, String> get objects => vault.objects;
  final files = <String, Song>{};
  final active = <String, CancelToken>{};
  final routes = <String, Song>{};
  final void Function(Song?) changed;
  late final HttpServer server;
  int limit = 5 * 1024 * 1024 * 1024;
  String? current;
  bool closed = false;
  // 播放中取消最后一处收藏时，保留当前流使用的对象，直到播放器释放。
  String? _playingKey;
  bool stored(Song s) =>
      objects.containsKey(s.url) || (s.url == current && _playingKey != null);
  void reconcile(Set<String> removed) {
    for (final url in removed) {
      if (url != current) forgetFile(url);
    }
    if (local) {
      for (final s in vault.music.tracks(vault.music.references)) {
        files[s.url] = s;
      }
    } else {
      save();
    }
  }

  void forgetFile(String url) {
    active[url]?.cancel();
    final removed = files.remove(url);
    if (removed != null && !local) used = (used - removed.bytes).clamp(0, used);
  }

  void release() {
    final url = current;
    if (url != null && _playingKey != null && objects[url] != _playingKey) {
      forgetFile(url);
      save();
    }
    current = null;
    _playingKey = null;
    routes.clear();
  }

  String remote(Song s) => vault.url('${key(s)}.${s.format.toLowerCase()}');
  String key(Song s) =>
      (current == s.url ? _playingKey : null) ?? objects[s.url] ?? s.id;
  File file(Song s) => File('${dir.path}/${key(s)}.${s.format.toLowerCase()}');
  File lyricFile(Song s) => File('${dir.path}/${key(s)}.lyrics');
  File cover(Song s) => File('${dir.path}/${key(s)}.jpg');
  int used = 0;
  Future<void> init() async {
    if (local) {
      reconcile({});
      return _startServer();
    }
    limit = await db.read('limit') ?? limit;
    final live = objects.values.toSet();
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File) continue;
      final name = f.uri.pathSegments.last;
      if (RegExp(r'^[a-f0-9]{64}\.[a-z0-9]+(\.part)?$').hasMatch(name) &&
          (!live.contains(name.split('.').first) || name.endsWith('.part'))) {
        await f.delete();
      }
    }
    for (final row in await db.read(dav.id) ?? []) {
      final s = Song.from(row);
      if (!stored(s)) continue;
      final f = file(s);
      if (f.existsSync()) {
        final length = f.lengthSync();
        if (length == 0 || (s.bytes != 0 && length != s.bytes)) {
          f.deleteSync();
          continue;
        }
        used += length;
        files[s.url] = s;
      }
    }
    trim();
    await _startServer();
  }

  Future<void> _startServer() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
  }

  void save() {
    if (!local) unawaited(db.save(dav.id, files.values.toList()));
  }

  void remove(Song s) {
    if (local || s.url == current) return;
    active[s.url]?.cancel();
    if (files.containsKey(s.url) && file(s).existsSync()) {
      used -= file(s).lengthSync();
    }
    for (final f in [file(s), cover(s), lyricFile(s)]) {
      if (f.existsSync()) f.deleteSync();
    }
    files.remove(s.url);
    save();
  }

  void setLimit(int bytes) {
    limit = bytes;
    unawaited(db.save('limit', bytes));
    trim();
  }

  void clearCache() {
    stopPreload();
    for (final song in files.values.toList()) {
      remove(song);
    }
  }

  void trim() {
    for (final s in files.values.toList()) {
      if (used <= limit) break;
      remove(s);
    }
  }

  Song? _wanted;
  String? _warming;

  void preload(Song? song) {
    if (local || (song != null && !stored(song))) {
      stopPreload();
      return;
    }
    _wanted = song;
    if (_warming != null && _warming != current && _warming != song?.url) {
      active[_warming]?.cancel();
    }
    if (_warming != null ||
        closed ||
        song == null ||
        current == null ||
        !files.containsKey(current) ||
        song.url == current ||
        active.containsKey(song.url) ||
        song.bytes + files[current]!.bytes > limit) {
      return;
    }
    final old = files[song.url];
    if (old != null) {
      if ((song.version.isEmpty || old.version == song.version) &&
          (song.bytes == 0 || old.bytes == song.bytes) &&
          file(song).existsSync()) {
        return;
      }
      remove(old);
    }
    final token = CancelToken();
    _warming = song.url;
    active[song.url] = token;
    unawaited(
      download(song, token).whenComplete(() {
        _warming = null;
        if (_wanted?.url != song.url || token.isCancelled) preload(_wanted);
      }),
    );
  }

  void stopPreload() {
    _wanted = null;
    if (_warming != current) active[_warming]?.cancel();
  }

  String open(Song s) {
    _wanted = null;
    if (_warming != s.url && _warming != current) active[_warming]?.cancel();
    release();
    _playingKey = objects[s.url];
    if (local && stored(s)) {
      current = s.url;
      return file(s).absolute.uri.toString();
    }
    final old = stored(s) ? files[s.url] : null;
    if (old != null) {
      if ((s.version.isEmpty || old.version == s.version) &&
          (s.bytes == 0 || old.bytes == s.bytes) &&
          file(s).existsSync()) {
        files.remove(s.url);
        files[s.url] = old;
        save();
        current = s.url;
        return file(s).absolute.uri.toString();
      }
      remove(s);
    }
    current = s.url;
    final id = hash('${key(s)}${Random.secure().nextInt(1 << 32)}');
    routes
      ..clear()
      ..[id] = s;
    return 'http://127.0.0.1:${server.port}/$id.${s.format.toLowerCase()}';
  }

  // Windows 分段读取尚未释放句柄时，短暂等待再重命名或清理临时文件。
  Future<void> _finishPart(void Function() action) async {
    for (var attempt = 0; ; attempt++) {
      try {
        action();
        return;
      } on FileSystemException catch (e) {
        if (!Platform.isWindows ||
            !const {5, 32}.contains(e.osError?.errorCode) ||
            attempt >= 10) {
          rethrow;
        }
        await Future.delayed(const Duration(milliseconds: 25));
      }
    }
  }

  Future<void> download(Song s, CancelToken token) async {
    final dest = file(s), part = File('${dest.path}.part');
    try {
      final res = await dav.client.get<ResponseBody>(
        remote(s),
        cancelToken: token,
        options: Options(
          headers: dav.headers(remote(s)),
          responseType: ResponseType.stream,
        ),
      );
      if (res.statusCode != 200) throw const FormatException();
      final expected =
          int.tryParse(res.headers.value('content-length') ?? '') ?? s.bytes;
      if (s.bytes == 0 && expected > 0) {
        s.bytes = expected;
      }
      await res.data!.stream.cast<List<int>>().pipe(part.openWrite());
      final length = await part.length();
      if (closed ||
          length == 0 ||
          (expected > 0 && length != expected) ||
          (s.bytes > 0 && length != s.bytes)) {
        throw const FormatException();
      }
      s.bytes = length;
      if (token.isCancelled ||
          (_warming == s.url && current != s.url && _wanted?.url != s.url)) {
        throw const FormatException();
      }
      await _finishPart(() {
        if (closed || token.isCancelled) throw const FormatException();
        part.renameSync(dest.path);
      });
      used += length;
      files[s.url] = s;
      trim();
      save();
      if (files.containsKey(s.url)) changed(s);
    } catch (_) {
      try {
        if (part.existsSync()) await _finishPart(() => part.deleteSync());
      } on FileSystemException {
        // 仍被占用的临时文件留给下次初始化清理。
      }
    } finally {
      active.remove(s.url);
    }
  }

  Future<void> serve(HttpRequest req) async {
    final out = req.response;
    try {
      final s = routes[req.uri.pathSegments.firstOrNull?.split('.').first];
      if (s == null || !['HEAD', 'GET'].contains(req.method)) {
        out.statusCode = 404;
        return;
      }
      if (!stored(s)) {
        final source = vault.source(s);
        final range = req.headers.value('range');
        final r = await source.audio(
          s.original,
          method: req.method,
          range: range,
        );
        out.statusCode = r.statusCode!;
        for (final name in [
          'content-type',
          'content-length',
          'content-range',
          'accept-ranges',
        ]) {
          final value = r.headers.value(name);
          if (value != null) out.headers.set(name, value);
        }
        await out.addStream(r.data!.stream);
        return;
      }
      final dest = file(s), part = File('${dest.path}.part');
      while (active[s.url]?.isCancelled == true && !closed) {
        await Future.delayed(const Duration(milliseconds: 15));
      }
      if (closed) return;
      if (!files.containsKey(s.url) && !active.containsKey(s.url)) {
        final token = CancelToken();
        active[s.url] = token;
        unawaited(download(s, token));
      }
      if (s.bytes == 0) {
        while (s.bytes == 0 && active.containsKey(s.url)) {
          await Future.delayed(const Duration(milliseconds: 30));
        }
      }
      final size = s.bytes > 0 ? s.bytes : dest.lengthSync();
      final range = req.headers.value('range'), span = rangeFor(range, size);
      out.headers.set('Accept-Ranges', 'bytes');
      if (span == null) {
        out.statusCode = 416;
        out.headers.set('Content-Range', 'bytes */$size');
        return;
      }
      final (start, end) = span;
      if (range != null) {
        out.statusCode = 206;
        out.headers.set('Content-Range', 'bytes $start-${end - 1}/$size');
      }
      out.headers.set(
        'Content-Type',
        'audio/${s.format == 'MP3' ? 'mpeg' : s.format.toLowerCase()}',
      );
      out.contentLength = end - start;
      if (req.method == 'HEAD') return;
      var pos = start;
      bool attempted = false;
      while (pos < end && !closed) {
        final source = dest.existsSync() ? dest : part;
        final available = source.existsSync() ? source.lengthSync() : 0;
        if (!attempted &&
            pos > available + 262144 &&
            active.containsKey(s.url)) {
          attempted = true;
          final r = await dav.client.get<ResponseBody>(
            remote(s),
            options: Options(
              headers: {
                ...dav.headers(remote(s)),
                'Range': 'bytes=$pos-${end - 1}',
              },
              responseType: ResponseType.stream,
            ),
          );
          if (r.statusCode == 206 &&
              r.headers.value('content-range')?.startsWith('bytes $pos-') ==
                  true) {
            await out.addStream(r.data!.stream);
            return;
          }
          await r.data!.stream.listen(null).cancel();
        }
        if (available <= pos) {
          if (!active.containsKey(s.url)) throw const FormatException();
          await Future.delayed(const Duration(milliseconds: 35));
          continue;
        }
        final next = min(available, end);
        try {
          await out.addStream(source.openRead(pos, next));
        } on FileSystemException {
          if (source == part && dest.existsSync()) continue;
          rethrow;
        }
        pos = next;
      }
    } catch (_) {
      try {
        out.statusCode = 502;
      } catch (_) {}
    } finally {
      try {
        await out.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    closed = true;
    for (final token in active.values) {
      token.cancel();
    }
    await server.close(force: true);
    await vault.cleanup(null);
    vault.close();
  }
}

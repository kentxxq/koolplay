import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:xml/xml.dart';
import 'lyrics.dart';

class Store extends GeneratedDatabase {
  Store(File f) : super(NativeDatabase(f));
  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => [];
  Future<void> setup() => customStatement(
    'CREATE TABLE IF NOT EXISTS state(k TEXT PRIMARY KEY,v TEXT NOT NULL)',
  );
  Future<dynamic> read(String k) async {
    final r = await customSelect(
      'SELECT v FROM state WHERE k=?',
      variables: [Variable(k)],
    ).getSingleOrNull();
    return r == null ? null : jsonDecode(r.read<String>('v'));
  }

  Future<void> save(String k, Object v) => customStatement(
    'INSERT OR REPLACE INTO state VALUES (?,?)',
    [k, jsonEncode(v)],
  );
}

String hash(String v) => sha256.convert(utf8.encode(v)).toString();

class Song {
  final String url, version;
  final bool folder;
  int bytes;
  String title, artist, album;
  String? lyricUrl;
  String lyricVersion = '';
  int seconds;
  Song(
    this.url, {
    this.version = '',
    this.folder = false,
    this.bytes = 0,
    this.title = '',
    this.artist = '',
    this.album = '',
    this.seconds = 0,
  });
  String get name => Uri.parse(
    url,
  ).pathSegments.lastWhere((e) => e.isNotEmpty, orElse: () => '/');
  String get label => title.isEmpty
      ? (folder ? name : name.replaceFirst(RegExp(r'\.[^.]+$'), ''))
      : title;
  String get format => name.split('.').last.toUpperCase();
  List toJson() => [
    url,
    version,
    folder,
    bytes,
    title,
    artist,
    album,
    seconds,
    lyricUrl,
    lyricVersion,
  ];
  factory Song.from(List l) =>
      Song(
          l[0],
          version: l[1],
          folder: l[2],
          bytes: l[3],
          title: l[4],
          artist: l[5],
          album: l[6],
          seconds: l[7],
        )
        ..lyricUrl = l.length > 8 ? l[8] : null
        ..lyricVersion = l.length > 9 ? l[9] : '';
}

class Dav {
  final Uri root;
  final String user, password;
  Dav(String address, this.user, this.password)
    : root = Uri.parse(address.endsWith('/') ? address : '$address/') {
    if (!['https', 'http'].contains(root.scheme) ||
        root.host.isEmpty ||
        root.userInfo.isNotEmpty ||
        root.hasQuery ||
        root.hasFragment) {
      throw const FormatException();
    }
  }
  final client = Dio(
    BaseOptions(
      followRedirects: false,
      connectTimeout: const Duration(seconds: 7),
      receiveTimeout: const Duration(seconds: 20),
    ),
  );
  String get id => hash('$root\n$user');
  Map<String, String> headers(String url) {
    if (Uri.parse(url).origin != root.origin) {
      throw const FormatException();
    }
    return {
      if (user.isNotEmpty)
        'Authorization':
            'Basic ${base64Encode(utf8.encode('$user:$password'))}',
      'Accept-Encoding': 'identity',
    };
  }

  Future<List<Song>> list(String path) async {
    final res = await client.request<String>(
      path,
      data:
          '<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/><getetag/><getlastmodified/></prop></propfind>',
      options: Options(
        method: 'PROPFIND',
        headers: {...headers(path), 'Depth': '1'},
        contentType: 'application/xml',
        responseType: ResponseType.plain,
      ),
    );
    return parse(path, res.data!);
  }

  static List<Song> parse(String path, String body) {
    final base = Uri.parse(path);
    final songs = <Song>[];
    final sidecars = <String, (String, String)>{};
    String stem(Uri value) => value.pathSegments.last
        .replaceFirst(RegExp(r'\.[^.]+$'), '')
        .toLowerCase();
    final xml = XmlDocument.parse(body);
    if (xml.rootElement.localName != 'multistatus') {
      throw const FormatException();
    }
    for (final node in xml.descendantElements.where(
      (n) => n.localName == 'response',
    )) {
      String prop(String key) =>
          node.descendantElements
              .where((e) => e.localName == key)
              .firstOrNull
              ?.innerText
              .trim() ??
          '';
      final href = prop('href');
      if (href.isEmpty) continue;
      final uri = base.resolve(href);
      if (uri.origin != base.origin ||
          uri.userInfo.isNotEmpty ||
          !uri.path.startsWith(base.path) ||
          uri.path == base.path) {
        continue;
      }
      final dir = node.descendantElements.any(
        (e) => e.localName == 'collection',
      );
      if (!dir &&
          RegExp(r'\.(lrc|txt)$', caseSensitive: false).hasMatch(uri.path)) {
        final name = stem(uri);
        if (!sidecars.containsKey(name) ||
            uri.path.toLowerCase().endsWith('.lrc')) {
          sidecars[name] = (
            uri.toString(),
            prop('getetag') + prop('getlastmodified'),
          );
        }
        continue;
      }
      if (!dir &&
          !RegExp(
            r'\.(mp3|flac|wav|m4a|aac|ogg|opus|aiff|alac|wma)$',
            caseSensitive: false,
          ).hasMatch(uri.path)) {
        continue;
      }
      final tag = prop('getetag');
      songs.add(
        Song(
          dir && !uri.path.endsWith('/') ? '$uri/' : uri.toString(),
          folder: dir,
          bytes: int.tryParse(prop('getcontentlength')) ?? 0,
          version: tag.isEmpty ? prop('getlastmodified') : tag,
        ),
      );
    }
    for (final song in songs.where((s) => !s.folder)) {
      final match = sidecars[stem(Uri.parse(song.url))];
      song.lyricUrl = match?.$1;
      song.lyricVersion = match?.$2 ?? '';
    }
    return songs..sort(
      (a, b) => a.folder == b.folder
          ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
          : a.folder
          ? -1
          : 1,
    );
  }
}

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
class Library {
  final Directory dir;
  final Store db;
  final Dav dav;
  final files = <String, Song>{};
  final active = <String, CancelToken>{};
  final routes = <String, Song>{};
  final void Function(Song?) changed;
  late final HttpServer server;
  int limit = 5 * 1024 * 1024 * 1024;
  String? current;
  bool closed = false;
  Library(this.dir, this.db, this.dav, this.changed);
  String key(Song s) => hash('${dav.id}${s.url}');
  File file(Song s) => File('${dir.path}/${key(s)}.${s.format.toLowerCase()}');
  File lyricFile(Song s) => File('${dir.path}/${key(s)}.lyrics');
  Future<String> fetchLyric(String url) async {
    final response = await dav.client.get<ResponseBody>(
      url,
      options: Options(
        headers: dav.headers(url),
        responseType: ResponseType.stream,
      ),
    );
    final data = <int>[];
    await for (final chunk in response.data!.stream) {
      if (data.length + chunk.length > 524288) throw const FormatException();
      data.addAll(chunk);
    }
    final text = decodeLyric(data);
    if (text.trimLeft().startsWith('<') || text.trim().isEmpty) {
      throw const FormatException();
    }
    return text;
  }

  File cover(Song s) => File('${dir.path}/${key(s)}.jpg');
  int used = 0;
  Future<void> init() async {
    limit = await db.read('limit') ?? limit;
    for (final row in await db.read(dav.id) ?? []) {
      final s = Song.from(row);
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
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
  }

  void save() => unawaited(db.save(dav.id, files.values.toList()));
  void remove(Song s) {
    if (s.url == current) return;
    if (files.containsKey(s.url) && file(s).existsSync()) {
      used -= file(s).lengthSync();
    }
    for (final f in [file(s), cover(s), lyricFile(s)]) {
      if (f.existsSync()) f.deleteSync();
    }
    files.remove(s.url);
    save();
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
    current = null;
    final old = files[s.url];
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

  Future<void> download(Song s, CancelToken token) async {
    final dest = file(s), part = File('${dest.path}.part');
    try {
      final res = await dav.client.get<ResponseBody>(
        s.url,
        cancelToken: token,
        options: Options(
          headers: dav.headers(s.url),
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
      part.renameSync(dest.path);
      used += length;
      files[s.url] = s;
      trim();
      save();
      if (files.containsKey(s.url)) changed(s);
    } catch (_) {
      if (part.existsSync()) part.deleteSync();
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
            s.url,
            options: Options(
              headers: {
                ...dav.headers(s.url),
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
    dav.client.close(force: true);
  }
}

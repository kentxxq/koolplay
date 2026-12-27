import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:xml/xml.dart';
import 'lyrics.dart';
part 'media_source.dart';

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
  String get id => hash(url);
  String get sourceId => Uri.parse(url).fragment;
  String get original => Uri.parse(url).removeFragment().toString();
  Song scoped(String source) {
    final row = toJson();
    row[0] = Uri.parse(url).replace(fragment: source).toString();
    return Song.from(row);
  }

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
        ..lyricUrl = l[8]
        ..lyricVersion = l[9];
}

enum SourceType {
  webdav('WebDAV'),
  emby('Emby'),
  jellyfin('Jellyfin'),
  openSubsonic('OpenSubsonic');

  const SourceType(this.label);
  final String label;
  SourceClient connect(String address, String user, String password) =>
      this == webdav
      ? Dav(address, user, password)
      : MediaServer(this, address, user, password);
  String identity(String root, String user) =>
      hash('${this == webdav ? "" : "$name:"}$root\n$user');
}

abstract class SourceClient {
  final SourceType type;
  Future<List<Song>> list(String path);
  Future<Response<ResponseBody>> audio(
    String path, {
    bool download = false,
    String method = 'GET',
    String? range,
  });
  Future<String> fetchLyric(String url) => throw const FormatException();

  final Uri root;
  final String user, password;
  SourceClient(this.type, String address, this.user, this.password)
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
  String get id => type.identity(root.toString(), user);
}

class Dav extends SourceClient {
  Dav(String address, String user, String password)
    : super(SourceType.webdav, address, user, password);
  @override
  Future<Response<ResponseBody>> audio(
    String path, {
    bool download = false,
    String method = 'GET',
    String? range,
  }) => client.request<ResponseBody>(
    path,
    options: Options(
      method: method,
      headers: {...headers(path), 'Range': ?range},
      responseType: ResponseType.stream,
    ),
  );

  Map<String, String> headers(String url) {
    final uri = Uri.parse(url);
    if (uri.origin != root.origin ||
        uri.userInfo.isNotEmpty ||
        !uri.path.startsWith(root.path)) {
      throw const FormatException();
    }
    return {
      if (user.isNotEmpty)
        'Authorization':
            'Basic ${base64Encode(utf8.encode('$user:$password'))}',
      'Accept-Encoding': 'identity',
    };
  }

  @override
  Future<String> fetchLyric(String url) async {
    final response = await client.get<ResponseBody>(
      url,
      options: Options(
        headers: headers(url),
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

  @override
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

Future<(Song, String?)> metadata(Song s, String path, String art) async {
  return Isolate.run(() {
    String? embedded;
    try {
      final m = readMetadata(File(path), getImage: true);
      embedded = m.lyrics;
      s.title = m.title ?? s.title;
      s.artist = m.artist ?? s.artist;
      s.album = m.album ?? s.album;
      s.seconds = m.duration?.inSeconds ?? s.seconds;
      if (m.pictures.isNotEmpty) {
        File(art).writeAsBytesSync(m.pictures.first.bytes);
      }
    } catch (_) {}
    return (s, embedded);
  });
}

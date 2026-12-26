import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/vault.dart';
import 'package:koolplay/audio_files.dart';
import 'package:koolplay/play_queue.dart';
import 'package:koolplay/playback.dart';

void main() {
  late Directory dir;
  late Store db;
  late HttpServer server;
  late String root;
  late Map<String, List<int>> files;
  late List<String> writes;
  late int version;
  late bool rejectDelete;
  final opened = <Vault>[];
  Future<Vault> open(String path, {bool cloud = false}) async {
    final v = Vault(
      db,
      Directory('${dir.path}/$path'),
      cloud ? Dav('${root}koolplay-lib/', '', '') : null,
      () {},
    );
    opened.add(v);
    await v.open((_) async => null);
    return v;
  }

  setUp(() async {
    dir = await (Directory(
      'debug',
    )..createSync()).createTemp('tmpfile-AI-vault-');
    db = Store(File('${dir.path}/data.db'));
    await db.setup();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    root = 'http://127.0.0.1:${server.port}/';
    version = 0;
    rejectDelete = false;
    writes = [];
    files = {
      for (final path in ['one', 'two']) ...{
        '/$path/song.mp3': utf8.encode('123456'),
        '/$path/song.lrc': utf8.encode('[00:02.00]歌词'),
      },
    };
    server.listen((r) async {
      final path = r.uri.path;
      final out = r.response;
      final body = await r.fold<List<int>>([], (a, b) => a..addAll(b));
      if (!['PROPFIND', 'GET', 'HEAD'].contains(r.method)) writes.add(path);
      switch (r.method) {
        case 'PROPFIND':
          out.statusCode = 207;
          out.write(
            '<multistatus xmlns="DAV:"><response><href>${path}song.mp3</href><getcontentlength>6</getcontentlength></response><response><href>${path}song.lrc</href></response><response><href>${path}koolplay-lib/</href><resourcetype><collection/></resourcetype></response></multistatus>',
          );
        case 'MKCOL':
          out.statusCode = 201;
        case 'HEAD':
          out.statusCode = files.containsKey(path) ? 200 : 404;
        case 'GET':
          if (!files.containsKey(path)) {
            out.statusCode = 404;
          } else {
            out.headers.set('etag', '"$version"');
            out.add(files[path]!);
          }
        case 'PUT':
          if ((r.headers.value('if-none-match') == '*' &&
                  files.containsKey(path)) ||
              (r.headers.value('if-match') != null &&
                  r.headers.value('if-match') != '"$version"')) {
            out.statusCode = 412;
          } else {
            files[path] = body;
            if (path.endsWith('library.json')) version++;
            out.headers.set('etag', '"$version"');
            out.statusCode = 201;
          }
        case 'DELETE':
          if (rejectDelete) {
            out.statusCode = 503;
          } else {
            out.statusCode = files.remove(path) == null ? 404 : 204;
          }
      }
      await out.close();
    });
  });
  tearDown(() async {
    for (final v in opened) {
      v.close();
    }
    opened.clear();
    await server.close(force: true);
    await db.close();
    await dir.delete(recursive: true);
    expect(writes.every((p) => p.startsWith('/koolplay-lib/')), isTrue);
  });
  Future<List<Song>> populate(Vault v) async {
    for (final path in ['one', 'two']) {
      final src = MusicSource(path, Dav('$root$path/', '', ''));
      v.sources[src.id] = src;
      await src.scan();
    }
    return v.search('SONG');
  }

  test('跨源同名歌曲、只读试听、本地离线与最后引用清理', () async {
    final v = await open('local');
    final rows = await populate(v);
    expect(rows.length, 2);
    expect(rows.first.id, isNot(rows.last.id));
    final song = rows.first;
    final l = AudioFiles(v, (_) {});
    await l.init();
    final client = HttpClient();
    try {
      final r = await (await client.getUrl(Uri.parse(l.open(song)))).close();
      expect(await r.transform(utf8.decoder).join(), '123456');
      expect(v.dir.listSync(), isEmpty);
      await v.import(song);
      v.music.setLiked([song], true);
      final mix = v.music.create('歌单', [song]);
      await v.commit();
      expect(v.search('song').length, 2);
      expect(v.file(v.names(song)[1]).readAsStringSync(), contains('歌词'));
      expect(l.open(song), startsWith('file:'));
      v.music.setLiked([song], false);
      await v.commit();
      final copy = await open('local');
      expect(copy.music.mixes.single.urls, [song.url]);
      final f = v.file(v.audio(song));
      expect(f.existsSync(), isTrue);
      v.music.delete(mix);
      await v.commit(playing: song.url);
      expect(f.existsSync(), isTrue);
      await v.cleanup(null);
      expect(f.existsSync(), isFalse);
      expect(v.dir.listSync().length, 1);
      expect(writes, isEmpty);
    } finally {
      client.close(force: true);
      await l.close();
    }
  });

  test('播放控制器连接本地库，浏览、收藏、跨歌单复用和回收', () async {
    final v = await open('local');
    final song = (await populate(v)).first;
    final playback = Playback()..db = db;
    await playback.activate(v);
    try {
      final root = await playback.browse('');
      final rows = await playback.browse(root[1].url);
      expect(rows.single.url, song.url);
      expect(
        await playback.change(() => v.music.setLiked(rows, true), rows),
        isTrue,
      );
      final path = playback.lib!.file(song);
      expect(await path.exists(), isTrue);
      expect(
        await playback.change(() => v.music.create('歌单', rows), rows),
        isTrue,
      );
      expect(
        await playback.change(() => v.music.setLiked(rows, false)),
        isTrue,
      );
      expect(await path.exists(), isTrue);
      expect((await playback.browse('mix/0')).single.url, song.url);
      expect(
        await playback.change(() => v.music.delete(v.music.mixes.single)),
        isTrue,
      );
      expect(await path.exists(), isFalse);
      expect(playback.lib!.files, isEmpty);
    } finally {
      await playback.lib!.close();
      playback.dispose();
    }
  });

  test('编辑失败回滚收藏、歌单和新增对象，重开后仍为上次提交的内容', () async {
    final v = await open('local');
    final songs = await populate(v);
    final a = songs.first, b = songs.last;
    await v.edit(() async {
      await v.import(a);
      v.music.setLiked([a], true);
      v.music.create('收藏夹', [a]);
    });
    await expectLater(
      v.edit(() async {
        await v.import(b);
        v.music.add(v.music.mixes.single, [b]);
        v.music.setLiked([a], false);
        throw StateError('模拟中断');
      }),
      throwsStateError,
    );
    expect(v.music.favorites, {a.url});
    expect(v.music.mixes.single.urls, [a.url]);
    expect(v.objects.keys, [a.url]);
    expect(
      v.dir.listSync().where((f) => f.path.endsWith('.mp3')),
      hasLength(1),
    );
    final reopened = await open('local');
    expect(reopened.music.snapshot(), v.music.snapshot());
    final removed = await reopened.edit(() async {
      reopened.music.setLiked([a], false);
      reopened.music.delete(reopened.music.mixes.single);
    });
    expect(removed, {a.url});
    expect(reopened.objects, isEmpty);
  });

  test('云端双向合并、重复同步、冲突保护及删除重试', () async {
    final local = await open('local');
    final rows = await populate(local);
    final a = rows.first, b = rows.last;
    await local.import(a);
    local.music.setLiked([a], true);
    local.music.create('通勤', [a]);
    local.queue = (PlayQueue()..replace([a], a.url)).snapshot(1000);
    await local.commit();
    final remote = await open('cloud', cloud: true);
    await populate(remote);
    await remote.import(b);
    remote.music.create('通勤', [b]);
    await remote.commit();
    await remote.checkWritable();
    await remote.merge(local, (_, _) {});
    final missing = '/koolplay-lib/${remote.audio(a)}';
    files.remove(missing);
    await remote.merge(local, (_, _) {});
    expect(files[missing], utf8.encode('123456'));
    expect(remote.music.mixes.single.urls, [b.url, a.url]);
    expect(remote.music.favorites, {a.url});
    expect(
      files.keys
          .where((p) => p.startsWith('/koolplay-lib/') && p.endsWith('.mp3'))
          .length,
      2,
    );
    final other = await open('other', cloud: true);
    final restored = PlayQueue()..restore(other.queue);
    expect(restored.current!.url, a.url);
    await local.merge(other, (_, _) {});
    expect(local.music.mixes.single.urls, [a.url, b.url]);
    expect(local.file(local.audio(b)).readAsStringSync(), '123456');
    final key = remote.audio(b);
    remote.music.delete(remote.music.mixes.single);
    rejectDelete = true;
    await remote.commit();
    expect(remote.pending, isNotEmpty);
    expect(files.containsKey('/koolplay-lib/$key'), isTrue);
    rejectDelete = false;
    await remote.cleanup(null);
    expect(files.containsKey('/koolplay-lib/$key'), isFalse);
    await expectLater(other.commit(), throwsA(anything));
    expect(files.containsKey('/one/song.mp3'), isTrue);
  });

  test('同步第二首失败时回滚第一首，保留目标原歌单', () async {
    final v = await open('local');
    final songs = await populate(v);
    for (final s in songs) {
      await v.import(s);
    }
    v.music.setLiked(songs, true);
    await v.commit();
    final remote = await open('cloud', cloud: true);
    remote.music.create('保留');
    await remote.commit();
    await v.file(v.audio(songs.last)).delete();
    await expectLater(
      remote.merge(v, (_, _) {}),
      throwsA(isA<FileSystemException>()),
    );
    expect(remote.music.mixes.single.name, '保留');
    expect(remote.objects, isEmpty);
    expect(files.keys.where((p) => p.startsWith('/koolplay-lib/')), [
      '/koolplay-lib/library.json',
    ]);
    expect(v.music.favorites.length, 2);
  });

  test('云端已入库歌曲读存储库，离线命中后清理缓存不影响云端', () async {
    final v = await open('cloud', cloud: true);
    final song = (await populate(v)).first;
    await v.import(song);
    v.music.setLiked([song], true);
    await v.commit();
    files.remove('/one/song.mp3');
    final key = '/koolplay-lib/${v.audio(song)}';
    final l = AudioFiles(v, (_) {});
    final client = HttpClient();
    await l.init();
    try {
      final r = await (await client.getUrl(Uri.parse(l.open(song)))).close();
      expect(await r.transform(utf8.decoder).join(), '123456');
      expect(l.used, 6);
      final cached = File.fromUri(Uri.parse(l.open(song)));
      expect(await cached.readAsString(), '123456');
      l.current = null;
      l.remove(song);
      expect(l.used, 0);
      expect(await cached.exists(), isFalse);
      expect(files[key], utf8.encode('123456'));
    } finally {
      client.close(force: true);
      await l.close();
    }
  });
}

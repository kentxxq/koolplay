import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/vault.dart';
import 'package:koolplay/audio_files.dart';

void main() {
  test('WebDAV 限定同源目录且只显示音频和文件夹', () {
    final rows = Dav.parse(
      'https://example.org/music/',
      '''<multistatus xmlns="DAV:">
 <response><href>/music/</href></response>
 <response><href>/music/a%20b.MP3</href><getcontentlength>90</getcontentlength></response>
 <response><href>/music/album</href><resourcetype><collection/></resourcetype></response>
 <response><href>/music/poster.jpg</href></response>
 <response><href>https://example.net/music/b.flac</href></response>
 </multistatus>''',
    );
    expect(rows.map((e) => e.name), ['album', 'a b.MP3']);
    expect(rows.last.bytes, 90);
    expect(
      () => Dav(
        'https://example.org',
        'fake_user',
        'fake_password',
      ).headers('https://example.net/'),
      throwsFormatException,
    );
  });
  test('Range 边界与尾部读取', () {
    expect(rangeFor('bytes=5-9', 10), (5, 10));
    expect(rangeFor('bytes=-3', 10), (7, 10));
    expect(rangeFor('bytes=2-', 10), (2, 10));
    expect(rangeFor('bytes=11-', 10), isNull);
    expect(rangeFor('bytes=5-3', 10), isNull);
  });
  test('带鉴权的分段读取、重启离线命中、版本变化失效', () async {
    final dir = (Directory(
      'debug',
    )..createSync()).createTempSync('tmpfile-AI-test');
    final db = Store(File('${dir.path}/db'));
    await db.setup();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = 'http://127.0.0.1:${origin.port}/';
    int count = 0;
    origin.listen((r) async {
      count++;
      expect(
        r.headers.value('authorization'),
        'Basic ${base64Encode(utf8.encode('fake_user:fake_password'))}',
      );
      r.response.contentLength = 10;
      r.response.write('0123456789');
      await r.response.close();
    });
    final cached = Completer<void>();
    AudioFiles make() {
      final v = Vault(db, dir, Dav(root, 'fake_user', 'fake_password'), () {});
      v.objects['${root}a.mp3'] = hash('a');
      return AudioFiles(v, (song) {
        if (song != null && !cached.isCompleted) cached.complete();
      });
    }

    final l = make();
    await l.init();
    final s = Song('${root}a.mp3', bytes: 10, version: 'v1');
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(l.open(s)));
    req.headers.set('Range', 'bytes=3-6');
    final res = await req.close();
    expect(res.statusCode, 206);
    expect(await utf8.decoder.bind(res).join(), '3456');
    // 分段响应结束时，后台下载可能还没有提交完整缓存。
    await cached.future.timeout(const Duration(seconds: 5));
    expect(count, 1);
    client.close(force: true);
    await origin.close(force: true);
    await l.close();
    final next = make();
    await next.init();
    expect(Uri.parse(next.open(s)).scheme, 'file');
    expect(next.file(s).readAsStringSync(), '0123456789');
    expect(Uri.parse(next.open(Song(s.url, version: 'v2'))).scheme, 'http');
    expect(next.files, isEmpty);
    await next.close();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('LRU 淘汰最旧文件并保护当前歌曲，重启清理不完整文件', () async {
    final dir = (Directory(
      'debug',
    )..createSync()).createTempSync('tmpfile-AI-test');
    final db = Store(File('${dir.path}/db'));
    await db.setup();
    AudioFiles make() {
      final v = Vault(db, dir, Dav('https://example.org', '', ''), () {});
      for (int i = 0; i < 3; i++) {
        v.objects['https://example.org/$i.flac'] = hash('$i');
      }
      return AudioFiles(v, (_) {});
    }

    final first = make();
    final songs = [
      for (int i = 0; i < 3; i++) Song('https://example.org/$i.flac', bytes: 3),
    ];
    for (final s in songs) {
      first.file(s).writeAsStringSync('123');
    }
    await db.save(first.dav.id, songs);
    await first.init();
    first.open(songs.first);
    first.limit = 6;
    first.trim();
    expect(first.files.keys, [songs.last.url, songs.first.url]);
    first.remove(songs.first);
    expect(first.used, 6);
    await first.close();
    first.file(songs.last).writeAsStringSync('x');
    final second = make();
    await second.init();
    expect(second.files.keys, [songs.first.url]);
    expect(second.used, 3);
    await second.close();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('目录未给大小时从 GET 响应获取，下载结束前可以读取首段', () async {
    final dir = (Directory(
      'debug',
    )..createSync()).createTempSync('tmpfile-AI-test');
    final db = Store(File('${dir.path}/db'));
    await db.setup();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = 'http://127.0.0.1:${origin.port}/';
    final finish = Completer<void>();
    origin.listen((r) async {
      r.response.contentLength = 65536;
      r.response.add(List.filled(32768, 42));
      await r.response.flush();
      await finish.future;
      r.response.add(List.filled(32768, 43));
      await r.response.close();
    });
    final v = Vault(db, dir, Dav(root, '', ''), () {});
    v.objects['${root}a.mp3'] = hash('a');
    final l = AudioFiles(v, (_) {});
    await l.init();
    final s = Song('${root}a.mp3');
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(l.open(s)));
      req.headers.set('Range', 'bytes=0-7');
      final res = await req.close().timeout(const Duration(seconds: 4));
      expect(await res.expand((b) => b).toList(), List.filled(8, 42));
      expect(l.files, isEmpty);
      finish.complete();
      for (int i = 0; i < 100 && l.files.isEmpty; i++) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
      expect(l.used, 65536);
    } finally {
      if (!finish.isCompleted) finish.complete();
      client.close(force: true);
      await origin.close(force: true);
      await l.close();
      await db.close();
      dir.deleteSync(recursive: true);
    }
  });
}

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/vault.dart';
import 'package:koolplay/audio_files.dart';
import 'package:koolplay/play_queue.dart';

void main() {
  final a = Song('a'), b = Song('b'), c = Song('c'), d = Song('d');
  test('批量插队去重、移动、删除保持当前歌曲', () {
    final q = PlayQueue()..replace([a, b, c], b.url);
    q.enqueue([d, a, b, a], next: true);
    expect(q.items, [b, d, a, c]);
    expect(q.upcoming, d);
    q.enqueue([d], next: false);
    expect(q.items, [b, a, c, d]);
    q.move(0, 2);
    expect(q.current, b);
    q.remove(a.url);
    expect(q.current, b);
    q.remove(b.url);
    expect(q.current, d);
    q.remove(d.url);
    expect(q.current, c);
    q.remove(c.url);
    expect(q.current, isNull);
    q.enqueue([a, b], next: true);
    expect(q.current, a);
  });
  test('单曲循环只影响自动切歌，洗牌跨轮返回、重启、预取一致', () {
    final q = PlayQueue()
      ..replace([a, b, c, d], c.url)
      ..cycle();
    q.step(1, auto: true);
    expect(q.current, c);
    expect(q.upcoming, isNull);
    q.step(1);
    expect(q.current, d);
    q.cycle();
    for (int round = 0; round < 10; round++) {
      final seen = <String>{};
      for (int i = 0; i < 4; i++) {
        final last = q.current!.url;
        expect(seen.add(last), isTrue);
        final next = q.upcoming!.url;
        expect(next, isNot(last));
        q.restore(jsonDecode(jsonEncode(q.snapshot(10))));
        q.step(1);
        expect(q.current!.url, next);
        q.step(-1);
        expect(q.current!.url, last);
        q.step(1);
        expect(q.current!.url, next);
      }
    }
    final url = q.current!.url;
    q.cycle();
    expect(q.items.map((s) => s.url), ['a', 'b', 'c', 'd']);
    expect(q.current!.url, url);
  });

  test('预加载不抢当前下载，命中缓存后不重复请求', () async {
    final dir = (Directory(
      'debug',
    )..createSync()).createTempSync('tmpfile-AI-warm-');
    final db = Store(File('${dir.path}/test.db'));
    await db.setup();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = 'http://127.0.0.1:${origin.port}/';
    final got = Completer<void>();
    final slow = Completer<void>();
    final release = Completer<void>();
    int requests = 0;
    origin.listen((r) async {
      if (r.uri.path == '/${hash('slow')}.mp3') {
        slow.complete();
        await release.future;
        await r.response.close();
        return;
      }
      requests++;
      r.response.write('abc');
      await r.response.close();
    });
    final v = Vault(db, dir, Dav(root, 'fake_user', 'fake_password'), () {});
    for (final name in ['a', 'b', 'slow']) {
      v.objects['$root$name.mp3'] = hash(name);
    }
    final l = AudioFiles(v, (_) => got.complete());
    await l.init();
    try {
      final first = Song('${root}a.mp3', bytes: 3),
          next = Song('${root}b.mp3', bytes: 3);
      l.open(first);
      l.preload(next);
      expect(l.active, isEmpty);
      l.file(first).writeAsStringSync('xyz');
      l.files[first.url] = first;
      l.used = 3;
      l.limit = 5;
      l.preload(next);
      expect(l.active, isEmpty);
      l.limit = 6;
      final stale = Song('${root}slow.mp3', bytes: 3);
      l.preload(stale);
      await slow.future.timeout(const Duration(seconds: 5));
      l.preload(next);
      l.preload(next);
      await got.future.timeout(const Duration(seconds: 5));
      expect(l.files.containsKey(stale.url), isFalse);
      expect(l.active.containsKey(stale.url), isFalse);
      expect(l.current, first.url);
      l.preload(next);
      expect(Uri.parse(l.open(next)).scheme, 'file');
      expect(l.file(next).readAsStringSync(), 'abc');
      expect(requests, 1);
    } finally {
      release.complete();
      await l.close();
      await origin.close(force: true);
      await db.close();
      dir.deleteSync(recursive: true);
    }
  });
}

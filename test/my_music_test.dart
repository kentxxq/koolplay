import 'package:flutter_test/flutter_test.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/my_music.dart';

void main() {
  final a = Song('https://example.org/a.mp3', version: 'v1'),
      b = Song('https://example.org/b.flac', version: 'v1'),
      c = Song('https://example.org/c.mp3', version: 'v1'),
      folder = Song('https://example.org/f/', folder: true);
  late MyMusic books;
  late int notifications;
  MyMusic read() => MyMusic(() {})..restore(books.snapshot());
  setUp(() {
    notifications = 0;
    books = MyMusic(() => notifications++);
  });

  test('歌单按标签稳定排序，缺失值放最后，反转后可恢复', () {
    final x = Song('x.mp3', artist: 'B', album: 'A', seconds: 10);
    final y = Song('y.mp3', artist: 'a', album: 'A', seconds: 20);
    final m = books.create('列表', [a, x, y]);
    books.sortMix(m, MixSort.artist);
    expect(m.urls, [y.url, x.url, a.url]);
    books.sortMix(m, MixSort.album);
    expect(m.urls, [y.url, x.url, a.url]);
    books.sortMix(m, MixSort.duration);
    expect(m.urls, [x.url, y.url, a.url]);
    books.sortMix(m, MixSort.title);
    expect(m.urls, [a.url, x.url, y.url]);
    books.sortMix(m, MixSort.reverse);
    expect(read().mixes.single.urls, [y.url, x.url, a.url]);
  });

  test('收藏按库隔离，去重并保留收藏顺序', () {
    expect(books.setLiked([a, b, a, folder], true), 2);
    expect(books.setLiked([a], true), 0);
    expect(read().liked.map((s) => s.url), [b.url, a.url]);
    expect((MyMusic(() {})).liked, isEmpty);
    expect(books.setLiked([b], false), 1);
    expect(read().favorites, [a.url]);
  });

  test('歌单批量去重、改名、拖动、单项与批量移除后重启', () {
    final m = books.create('  路上  ', [a, a, folder]);
    expect(books.add(m, [a, b, c]), 2);
    expect(books.validate('路上'), isNotNull);
    expect(books.validate('LU上'), isNull);
    expect(books.validate('  '), isNotNull);
    books.rename(m, '夜航');
    expect(books.validate('夜航', m), isNull);
    books.reorder(m, 0, 2);
    books.reorder(m, -1, 0);
    books.reorder(m, 0, 99);
    final loaded = read().mixes.single;
    expect(loaded.name, '夜航');
    expect(loaded.urls, [b.url, c.url, a.url]);
    books.remove(m, b.url);
    expect(books.removeMany(m, [c.url, b.url]), 1);
    expect(read().mixes.single.urls, [a.url]);
    books.delete(m);
    expect(read().mixes, isEmpty);
  });

  test('保存播放次数和最后播放时间，历史不产生歌曲引用', () {
    books.setLiked([a], true);
    books.create('通勤', [b]);
    books.record(a, now: DateTime(2026, 1, 1));
    books.record(a, now: DateTime(2026, 1, 2));
    books.record(b, now: DateTime(2026, 1, 3));
    books.record(c, now: DateTime(2026, 1, 4));
    books.updateTags(Song(a.url, version: 'v1', title: '春天'));
    final restored = read();
    expect(restored.history[a.url]?.count, 2);
    expect(restored.history[a.url]?.at, DateTime(2026, 1, 2));
    expect((MyMusic(() {})).history, isEmpty);
    expect(restored.references, {a.url, b.url});
    expect(restored.liked.single.title, '春天');
  });

  test('元数据合并防止裸 WebDAV 对象覆盖，保留歌词信息', () {
    final tagged = Song(
      a.url,
      version: 'v1',
      bytes: 1234,
      title: '晴天',
      artist: '歌手A',
      album: '专辑A',
      seconds: 215,
    );
    books.setLiked([tagged], true);
    // 清除缓存后从 WebDAV 拿到的裸对象再次操作不应抹掉已保存的标签
    final bare = Song(a.url, version: 'v1', bytes: 1234)
      ..lyricUrl = 'https://example.org/a.lrc'
      ..lyricVersion = 'l1';
    books.record(bare, now: DateTime(2026, 2, 1));
    final m = books.create('常听', [bare]);

    final loaded = read();
    final saved = loaded.liked.single;
    expect(saved.title, '晴天');
    expect(saved.artist, '歌手A');
    expect(saved.album, '专辑A');
    expect(saved.seconds, 215);
    expect(saved.lyricUrl, 'https://example.org/a.lrc');
    expect(saved.lyricVersion, 'l1');
    expect(loaded.tracks(m.urls).single.title, '晴天');

    // 仅在历史中的歌曲更新标签也会通知刷新
    books.record(Song(c.url, version: 'v1'), now: DateTime(2026, 2, 2));
    final beforeNotify = notifications;
    books.updateTags(Song(c.url, version: 'v1', title: '夜曲', seconds: 180));
    expect(notifications, greaterThan(beforeNotify));
    expect(read().tracks([c.url]).single.title, '夜曲');
  });

  test('拒绝缺少歌曲的清单', () {
    books.setLiked([a], true);
    final state = books.snapshot()..['songs'] = [];
    expect(() => books.restore(state), throwsFormatException);
  });

  test('未播放、重复位置更新、暂停恢复不重复计数', () {
    final counter = PlayCounter();
    const tick = Duration(milliseconds: 40);
    expect(counter.observe(1, Duration.zero, playing: true), false);
    expect(counter.observe(1, tick, playing: false), false);
    expect(counter.observe(1, tick, playing: true), true);
    expect(counter.observe(1, tick, playing: false), false);
    expect(counter.observe(1, tick, playing: true), false);
    expect(counter.observe(2, tick, playing: true), true);
  });
}

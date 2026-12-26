import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:koolplay/main.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/my_music.dart';
import 'package:koolplay/playback.dart';
import 'package:media_kit/media_kit.dart';

class _Player extends Fake implements Player {
  bool stopped = false;
  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  PlayerState get state => const PlayerState();
}

class _Store extends Fake implements Store {
  @override
  Future<void> customStatement(String statement, [List<dynamic>? args]) async {}
}

class _Playback extends Playback {
  final testPlayer = _Player();
  @override
  Player get player => testPlayer;
  @override
  bool get playing => false;
  @override
  Future<List<Song>> browse(String path) async => List.of(queue);
  @override
  void persist() {}
}

void main() {
  testWidgets('窄屏插队、队列移除、定位和歌单排序', (tester) async {
    tester.view.physicalSize = const Size(390, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = _Playback();
    final db = _Store();
    p.lib = Library(
      Directory('debug'),
      db,
      Dav('https://example.org/', '', ''),
      (_) {},
    );
    p.personal = MyMusic(db, 'test', p.notifyListeners, () => fail('写入失败'));
    final songs = [Song('c.mp3'), Song('b.mp3'), Song('a.mp3')];
    p.order.replace(songs, 'c.mp3');
    final mix = p.personal!.create('测试歌单', songs);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playback.overrideWithValue(p)],
        child: const KoolPlay(),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('更多').last);
    await tap(find.text('下一首播放'));
    expect(p.order.upcoming!.url, 'a.mp3');
    await tap(find.byTooltip('播放队列'));
    await tap(find.byTooltip('定位当前歌曲'));
    await tap(find.byTooltip('更多').last);
    await tap(find.text('从队列移除'));
    expect(p.queue.length, 2);
    await tap(find.byTooltip('关闭').last);
    await tap(find.text('我的'));
    await tap(find.text('歌单'));
    await tap(find.text('测试歌单'));
    await tap(find.byTooltip('歌单排序'));
    await tap(find.text('按歌名升序'));
    expect(mix.urls, ['a.mp3', 'b.mp3', 'c.mp3']);
    expect(p.queue.first.url, 'c.mp3');
    tester.view.physicalSize = const Size(1160, 764);
    await tester.pumpAndSettle();
    await tap(find.byTooltip('播放队列'));
    await tap(find.byTooltip('清空队列'));
    await tap(find.text('取消'));
    expect(p.queue.length, 2);
    await tap(find.byTooltip('清空队列'));
    await tap(find.text('清空'));
    expect(p.queue, isEmpty);
    expect(p.testPlayer.stopped, isTrue);
    expect(find.byTooltip('播放队列'), findsNothing);
    p.lib!.dav.client.close();
  });
}

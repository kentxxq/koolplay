import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:koolplay/main.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/vault.dart';
import 'package:koolplay/audio_files.dart';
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

class _Store extends Fake implements Store {}

class _Playback extends Playback {
  _Playback() {
    lib = AudioFiles(
      Vault(_Store(), Directory('debug'), null, notifyListeners),
      (_) {},
    );
  }
  @override
  Future<bool> change(
    void Function() action, [
    List<Song> songs = const [],
  ]) async {
    action();
    return true;
  }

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

class _SearchServer extends MediaServer {
  _SearchServer(SourceType type)
    : super(type, 'https://example.org/', 'fake_user', 'fake_password');
  final pending = Completer<(List<Song>, bool)>();
  bool fail = true;
  @override
  Future<(List<Song>, bool)> page(String keyword, int offset) async {
    if (keyword == '旧') return pending.future;
    if (type == SourceType.emby && fail) throw const FormatException();
    return ([Song('$root$offset.mp3', title: '${type.label}$offset')], false);
  }
}

void main() {
  testWidgets('远程搜索保留成功结果、忽略过期响应、单独重试失败来源', (tester) async {
    final p = _Playback();
    final servers = [
      _SearchServer(SourceType.emby),
      _SearchServer(SourceType.jellyfin),
    ];
    for (final api in servers) {
      p.vault!.sources[api.id] = MusicSource(api.type.label, api);
    }
    addTearDown(p.vault!.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playback.overrideWithValue(p)],
        child: const KoolPlay(),
      ),
    );
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    for (final q in ['旧', '新']) {
      await tester.enterText(find.byType(TextField), q);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    for (final api in servers) {
      api.pending.complete(([Song('old.mp3', title: '旧歌')], false));
    }
    await tester.pumpAndSettle();
    expect(find.text('旧歌'), findsNothing);
    expect(find.text('Jellyfin0'), findsOneWidget);
    servers.first.fail = false;
    await tester.tap(find.textContaining('查询失败'));
    await tester.pumpAndSettle();
    expect(find.text('Emby0'), findsOneWidget);
    expect(find.text('Jellyfin0'), findsOneWidget);
  });

  testWidgets('导航背景延伸至屏幕底边，内容避开安全区和键盘', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = _Playback();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playback.overrideWithValue(p)],
        child: const KoolPlay(),
      ),
    );
    for (final (w, h, top, bottom, side) in [
      (320, 568, 20, 0, 0),
      (390, 844, 47, 34, 0),
      (430, 932, 59, 34, 0),
      (740, 375, 0, 21, 44),
      (768, 1024, 24, 20, 0),
    ]) {
      tester.view.physicalSize = Size(w.toDouble(), h.toDouble());
      final padding = FakeViewPadding(
        top: top.toDouble(),
        bottom: bottom.toDouble(),
        left: side.toDouble(),
        right: side.toDouble(),
      );
      tester.view.viewPadding = padding;
      tester.view.padding = padding;
      await tester.pumpAndSettle();
      final nav = tester.getRect(find.byType(NavigationBar));
      expect(nav.bottom, h);
      expect(nav.width, w);
      expect(
        tester.getRect(find.text('设置')).right,
        lessThanOrEqualTo(w - side),
      );
      expect(nav.height, 64 + bottom);
      expect(
        tester.getRect(find.text('设置')).bottom,
        lessThanOrEqualTo(h - bottom),
      );
      expect(tester.takeException(), isNull);
    }
    appearance.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(NavigationBar)).bottom, 1024);
    appearance.value = ThemeMode.system;
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.padding = const FakeViewPadding(top: 24);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(NavigationBar)).bottom, 724);
    expect(tester.getRect(find.byType(NavigationBar)).height, 64);
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('音乐源'), findsOneWidget);
    expect(find.text('缓存'), findsNothing);
    await tester.tap(find.byTooltip('添加音乐源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('WebDAV').last);
    await tester.pumpAndSettle();
    for (final type in SourceType.values) {
      expect(find.text(type.label), findsWidgets);
    }
    await tester.tap(find.text('Jellyfin').last);
    await tester.pumpAndSettle();
    expect(find.text('服务器地址'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('窄屏插队、队列移除、定位和歌单排序', (tester) async {
    tester.view.physicalSize = const Size(390, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = _Playback();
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

    tester.view.physicalSize = const Size(740, 375);
    tester.view.padding = const FakeViewPadding(
      left: 44,
      right: 44,
      bottom: 21,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tap(find.text('搜索').last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 210);
    tester.view.padding = const FakeViewPadding(left: 44, right: 44);
    await tester.enterText(find.byType(TextField), 'song');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.padding = FakeViewPadding.zero;
    tester.view.physicalSize = const Size(390, 840);
    await tester.pumpAndSettle();
    await tap(find.text('音乐').last);
    tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    await tester.pumpAndSettle();
    await tap(find.text('c').last);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.getRect(find.byTooltip('收起')).top, greaterThanOrEqualTo(47));
    await tap(find.byTooltip('收起'));
    expect(tester.getRect(find.byType(NavigationBar)).height, 98);
    await tap(find.text('测试歌单'));
    await tap(find.byTooltip('更多').last);
    await tap(find.text('下一首播放'));
    expect(p.order.upcoming!.url, 'a.mp3');
    await tap(find.byTooltip('播放队列'));
    await tap(find.byTooltip('定位当前歌曲'));
    await tap(find.byTooltip('更多').last);
    await tap(find.text('从队列移除'));
    expect(p.queue.length, 2);
    await tap(find.byTooltip('关闭').last);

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
  });
}

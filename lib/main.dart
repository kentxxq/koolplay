import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'library.dart';
import 'playback.dart';
import 'lyric_view.dart';
import 'my_music.dart';
part 'personal_view.dart';

final playback = Provider<Playback>((ref) => Playback());
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final scope = ProviderContainer();
  await scope.read(playback).init();
  appearance.value =
      ThemeMode.values[await scope.read(playback).db.read('theme') ?? 0];
  runApp(UncontrolledProviderScope(container: scope, child: const KoolPlay()));
}

const green = Color(0xff087d68);
const pages = ['音乐', '我的', '设置'];
const icons = [
  Icons.library_music_outlined,
  Icons.person_outline_rounded,
  Icons.tune_rounded,
];
const modes = [
  Icons.repeat_rounded,
  Icons.repeat_one_rounded,
  Icons.shuffle_rounded,
];
String clock(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
String size(int n) => n >= 1073741824
    ? '${(n / 1073741824).toStringAsFixed(2)} GB'
    : '${(n / 1048576).toStringAsFixed(1)} MB';
ThemeData design(Brightness b) {
  final dark = b == Brightness.dark;
  final colors = ColorScheme.fromSeed(seedColor: green, brightness: b).copyWith(
    primary: dark ? const Color(0xff70e0be) : green,
    surface: dark ? const Color(0xff171b1c) : const Color(0xfffbfcfc),
  );
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
    sliderTheme: const SliderThemeData(
      trackHeight: 3,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 5),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surfaceContainerLow,
      border: OutlineInputBorder(
        borderSide: BorderSide.none,
        borderRadius: BorderRadius.circular(14),
      ),
    ),
  );
}

final appearance = ValueNotifier(ThemeMode.system);

class KoolPlay extends StatelessWidget {
  const KoolPlay({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: appearance,
    builder: (context, mode, _) => MaterialApp(
      themeMode: mode,
      title: 'KoolPlay',
      debugShowCheckedModeBanner: false,
      theme: design(Brightness.light),
      darkTheme: design(Brightness.dark),
      home: const Home(),
    ),
  );
}

class Home extends ConsumerStatefulWidget {
  const Home({super.key});
  @override
  ConsumerState<Home> createState() => HomeState();
}

class HomeState extends ConsumerState<Home> {
  late final Playback p = ref.read(playback);
  late final address = TextEditingController(text: p.lib?.dav.root.toString());
  late final user = TextEditingController(text: p.lib?.dav.user);
  late final password = TextEditingController(text: p.lib?.dav.password);
  int page = 0, revision = 0, section = 0;
  Mix? opened;
  bool popular = false;
  final selection = <String>{};
  bool selecting = false;
  void stopSelecting() {
    selecting = false;
    selection.clear();
  }

  bool offline = false;
  bool busy = false, full = false, queue = false, wide = false;
  String? error;
  List<Song> items = [], crumbs = [];
  late ColorScheme c;
  Color? tone;
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        p.persist();
        await p.player.stop();
        await p.lib?.close();
        await p.personal?.flush();
        await p.db.close();
        return AppExitResponse.exit;
      },
      onPause: p.persist,
    );
    if (p.lib != null) load();
  }

  @override
  void dispose() {
    queueScroll.dispose();
    lifecycle.dispose();
    address.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  void update() {
    if (mounted) setState(() {});
  }

  Future<void> load() async {
    final n = ++revision;
    busy = true;
    error = null;
    offline = false;
    items = [];
    update();
    try {
      final rows = await p.browse(crumbs.lastOrNull?.url ?? '');
      if (n == revision) items = rows;
    } catch (_) {
      if (n == revision) {
        if (p.lib?.files.isNotEmpty == true) {
          crumbs.clear();
          offline = true;
        } else {
          error = '无法连接音乐库，暂无可离线播放的歌曲';
        }
      }
    }
    if (n == revision) {
      busy = false;
      update();
    }
  }

  Future<void> connect() async {
    busy = true;
    error = null;
    update();
    try {
      final dav = Dav(address.text.trim(), user.text, password.text);
      final rows = await dav.list(dav.root.toString());
      await p.connect(dav);
      offline = false;
      items = rows;
      crumbs.clear();
      opened = null;
      stopSelecting();
      page = 0;
    } catch (_) {
      error = '连接失败，请检查地址、账号和密码';
    }
    busy = false;
    update();
  }

  void go(int i) {
    revision++;
    busy = false;
    stopSelecting();
    opened = null;
    page = i;
    queue = false;
    full = false;
    error = null;
    if (i == 0 && p.lib != null) load();
    update();
  }

  final queueScroll = ScrollController();
  void locate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !queueScroll.hasClients) return;
      final pos = queueScroll.position;
      queueScroll.jumpTo(
        (p.index * 68.0 - (pos.viewportDimension - 68) / 2).clamp(
          0.0,
          pos.maxScrollExtent,
        ),
      );
    });
  }

  void nextMode() {
    p.editQueue((q) => q.cycle());
    if (queue) locate();
  }

  void enqueue(List<Song> songs, bool next) {
    p.editQueue((q) => q.enqueue(songs, next: next));
    if (selecting) stopSelecting();
    update();
    message(next ? '已设为下一首播放' : '已添加到队列末尾');
  }

  void openQueue() {
    queue = !queue;
    if (queue) locate();
    update();
  }

  void expand() {
    if (p.song == null) return;
    full = !full;
    queue = false;
    update();
  }

  Widget button(
    IconData icon,
    String tip,
    VoidCallback? tap, [
    double scale = 21,
  ]) => IconButton(
    tooltip: tip,
    onPressed: tap,
    icon: Icon(icon, size: scale),
  );
  Widget text(String s, [double font = 14, bool bold = false, Color? color]) =>
      Text(
        s,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: font,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          color: color,
        ),
      );
  Widget art(Song? s, double side) {
    final file = s == null ? null : p.lib?.cover(s);
    final available = file != null && file.existsSync();
    return ClipRRect(
      borderRadius: BorderRadius.circular((side * .17).clamp(6, 24)),
      child: SizedBox.square(
        dimension: side,
        child: available
            ? Image.file(
                file,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback(side, s),
              )
            : fallback(side, s),
      ),
    );
  }

  Widget fallback(double side, Song? s) {
    final tint = s == null
        ? 0
        : s.name.codeUnits.fold<int>(0, (v, x) => v * 31 + x).abs() % 6;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: const [
            [Color(0xff91dbc4), Color(0xff267c7c), Color(0xff273a56)],
            [Color(0xfff8d4ae), Color(0xffc6756b), Color(0xff653d57)],
            [Color(0xffc5c1fc), Color(0xff8075b8), Color(0xff35315b)],
            [Color(0xfff7d185), Color(0xffc3853b), Color(0xff6c4931)],
            [Color(0xff92cbef), Color(0xff427ca2), Color(0xff1d365c)],
            [Color(0xffccd795), Color(0xff71895d), Color(0xff364434)],
          ][tint],
        ),
      ),
      child: Icon(
        Icons.graphic_eq_rounded,
        size: side * .55,
        color: Colors.white,
      ),
    );
  }

  Widget brand() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      fallbackIcon(),
      const SizedBox(width: 10),
      Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: text('KoolPlay', 21, true),
        ),
      ),
    ],
  );
  Widget fallbackIcon() => Container(
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: c.primary,
      borderRadius: BorderRadius.circular(11),
    ),
    child: Icon(Icons.graphic_eq_rounded, color: c.onPrimary),
  );
  Widget nav(int i) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 14),
    child: ListTile(
      selected: i == page && !full,
      selectedTileColor: c.primary.withValues(alpha: .11),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(icons[i]),
      title: text(pages[i], 15, true),
      onTap: () => go(i),
    ),
  );
  Widget side() => Material(
    color: c.surfaceContainerLow,
    child: SizedBox(
      width: 198,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 32, 0, 42),
            child: brand(),
          ),
          nav(0),
          nav(1),
          const Spacer(),
          nav(2),
          const SizedBox(height: 20),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    c = Theme.of(context).colorScheme;
    wide = MediaQuery.sizeOf(context).width >= 820;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (page != 2) p.toggle();
        },
        const SingleActivator(
          LogicalKeyboardKey.arrowRight,
          control: true,
        ): () =>
            p.step(1),
        const SingleActivator(
          LogicalKeyboardKey.arrowLeft,
          control: true,
        ): () =>
            p.step(-1),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (!queue && !full) {
            if (selecting) {
              stopSelecting();
            } else {
              opened = null;
            }
          }
          queue = false;
          full = false;
          update();
        },
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: p,
          builder: (context, _) {
            if (p.song == null) {
              full = false;
              queue = false;
            }
            final panel = queuePanel();
            return PopScope(
              canPop:
                  !queue &&
                  !full &&
                  !selecting &&
                  opened == null &&
                  (page != 0 || crumbs.isEmpty),
              onPopInvokedWithResult: (didPop, result) {
                if (didPop) return;
                if (queue) {
                  openQueue();
                } else if (full) {
                  expand();
                } else if (selecting) {
                  stopSelecting();
                  update();
                } else if (opened != null) {
                  opened = null;
                  update();
                } else {
                  crumbs.removeLast();
                  load();
                }
              },
              child: Scaffold(
                body: SafeArea(
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                if (wide && !full) side(),
                                Expanded(child: full ? immersive() : body()),
                                if (queue &&
                                    wide &&
                                    MediaQuery.sizeOf(context).width >= 990)
                                  SizedBox(width: 310, child: panel),
                              ],
                            ),
                          ),
                          if (p.problem != null)
                            ListTile(
                              title: text(p.problem!),
                              trailing: button(Icons.close, '关闭', () {
                                p.problem = null;
                                update();
                              }),
                            ),
                          if (!full && p.song != null) bar(),
                          if (!wide && !full)
                            NavigationBar(
                              height: 64,
                              selectedIndex: page,
                              onDestinationSelected: go,
                              destinations: [
                                for (int i = 0; i < pages.length; i++)
                                  NavigationDestination(
                                    icon: Icon(icons[i]),
                                    label: pages[i],
                                  ),
                              ],
                            ),
                        ],
                      ),
                      if (queue &&
                          (!wide ||
                              MediaQuery.sizeOf(context).width < 990)) ...[
                        ModalBarrier(
                          color: Colors.black38,
                          onDismiss: openQueue,
                        ),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor: .68,
                            child: panel,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget body() => Padding(
    padding: EdgeInsets.fromLTRB(
      wide ? 36 : 18,
      wide ? 30 : 12,
      wide ? 36 : 18,
      0,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (page == 1 && opened != null)
              button(Icons.arrow_back_ios_new_rounded, '返回歌单', () {
                opened = null;
                stopSelecting();
                update();
              }),
            if (page == 0 && crumbs.isNotEmpty)
              button(Icons.arrow_back_ios_new_rounded, '返回', () {
                stopSelecting();
                crumbs.removeLast();
                load();
              }),
            Expanded(
              child: text(
                page == 0
                    ? crumbs.lastOrNull?.name ?? '音乐'
                    : page == 1
                    ? opened?.name ?? '我的音乐'
                    : pages[page],
                26,
                true,
              ),
            ),
            if (page == 1 && opened != null) mixMenu(opened!),
            PopupMenuButton<ThemeMode>(
              tooltip: '外观',
              icon: Icon(
                c.brightness == Brightness.light
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
                size: 21,
              ),
              initialValue: appearance.value,
              itemBuilder: (_) => [
                for (final item in ThemeMode.values)
                  PopupMenuItem(
                    value: item,
                    child: Text(['跟随系统', '浅色', '深色'][item.index]),
                  ),
              ],
              onSelected: (m) {
                appearance.value = m;
                p.db.save('theme', m.index);
              },
            ),
            if (page == 0 && p.lib != null)
              button(
                Icons.refresh_rounded,
                '刷新',
                busy
                    ? null
                    : () {
                        stopSelecting();
                        load();
                      },
              ),
          ],
        ),
        const SizedBox(height: 18),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Padding(
            padding: const EdgeInsets.all(10),
            child: Text(error!, style: TextStyle(color: c.error)),
          ),
        Expanded(
          child: switch (page) {
            2 => settings(),
            1 => p.personal == null ? welcome() : myPage(),
            _ => p.lib == null ? welcome() : library(),
          },
        ),
      ],
    ),
  );
  Widget welcome() => Center(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          art(null, 108),
          const SizedBox(height: 25),
          text('连接你的音乐库', 22, true),
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: () => go(2),
            icon: const Icon(Icons.add_rounded),
            label: const Text('连接 WebDAV'),
          ),
        ],
      ),
    ),
  );
  Future<void> clearCache() async {
    final library = p.lib;
    if (library == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空缓存？'),
        content: library.current == null ? null : const Text('保留正在播放的歌曲'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || library != p.lib) return;
    library.stopPreload();
    for (final song in library.files.values.toList()) {
      library.remove(song);
    }
    update();
  }

  Widget settings() => ListView(
    children: [
      Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              text('WebDAV', 18, true),
              const SizedBox(height: 18),
              for (final e in [
                (address, '服务器地址'),
                (user, '用户名'),
                (password, '密码'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: TextField(
                    controller: e.$1,
                    obscureText: e.$1 == password,
                    autocorrect: false,
                    decoration: InputDecoration(labelText: e.$2),
                  ),
                ),
              FilledButton(
                onPressed: busy ? null : connect,
                child: const Text('测试并保存'),
              ),
              const SizedBox(height: 30),
              text('缓存', 18, true),
              Row(
                children: [
                  const Expanded(child: Text('缓存上限')),
                  DropdownButton<int>(
                    value: (p.lib?.limit ?? p.cacheLimit) ~/ 1073741824,
                    items: [
                      for (final gb in [1, 2, 5, 10, 20, 50])
                        DropdownMenuItem(value: gb, child: Text('$gb GB')),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      p.cacheLimit = v * 1073741824;
                      p.lib?.limit = p.cacheLimit;
                      p.db.save('limit', p.cacheLimit);
                      p.lib?.trim();
                      update();
                    },
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: text(
                      '已用 ${size(p.lib?.used ?? 0)} · ${p.lib?.files.length ?? 0} 首',
                      14,
                      false,
                      c.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    onPressed:
                        p.lib?.files.keys.any((url) => url != p.lib?.current) ==
                            true
                        ? clearCache
                        : null,
                    child: const Text('清空缓存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ],
  );
  Widget library() {
    final l = p.lib;
    final rows = offline
        ? (l?.files.values.toList().reversed.toList() ?? <Song>[])
        : items;
    return trackList(rows);
  }

  Widget trackList(
    List<Song> rows, {
    bool history = false,
    Mix? mix,
    String? empty,
  }) {
    final songs = rows.where((s) => !s.folder).toList();
    final inSelect = selecting && songs.isNotEmpty;
    final columns =
        wide && (!queue || MediaQuery.sizeOf(context).width >= 1090);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (inSelect)
          selectionBar(songs, mix: mix, history: history)
        else
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: songs.isEmpty
                    ? null
                    : () => p.select(songs, songs.first),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('播放全部'),
              ),
              text(
                '${songs.length} 首${page == 0 && offline ? '  ·  离线' : ''}',
                13,
                false,
                c.onSurfaceVariant,
              ),
              if (songs.isNotEmpty)
                button(Icons.checklist_rounded, '批量操作', () {
                  selecting = true;
                  update();
                }),
              if (mix != null && songs.length > 1)
                PopupMenuButton<MixSort>(
                  tooltip: '歌单排序',
                  icon: const Icon(Icons.sort_rounded),
                  onSelected: (sort) => p.personal!.sortMix(mix, sort),
                  itemBuilder: (_) => [
                    for (final sort in MixSort.values)
                      PopupMenuItem(
                        value: sort,
                        child: Text(
                          sort == MixSort.reverse
                              ? sort.label
                              : '按${sort.label}升序',
                        ),
                      ),
                  ],
                ),
              if (history && songs.isNotEmpty) ...[
                ActionChip(
                  avatar: const Icon(Icons.swap_vert_rounded, size: 17),
                  label: Text(popular ? '按播放次数' : '按最近播放'),
                  side: BorderSide.none,
                  backgroundColor: c.surfaceContainerHigh,
                  onPressed: () {
                    popular = !popular;
                    update();
                  },
                ),
                button(Icons.delete_outline_rounded, '清空历史', clearHistory),
              ],
            ],
          ),
        const SizedBox(height: 14),
        if (columns)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(flex: 5, child: text('标题', 13, false, c.outline)),
                Expanded(
                  flex: 3,
                  child: text(history ? '最近播放' : '专辑', 13, false, c.outline),
                ),
                SizedBox(
                  width: 88,
                  child: text(history ? '次数' : '格式', 13, false, c.outline),
                ),
                SizedBox(
                  width: inSelect ? 54 : 150,
                  child: text('时长', 13, false, c.outline),
                ),
              ],
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: text(
                    empty ??
                        (busy || error != null
                            ? ''
                            : offline
                            ? '暂无可离线播放的歌曲'
                            : '此目录暂无音乐'),
                    15,
                    false,
                    c.outline,
                  ),
                )
              : mix != null && !inSelect
              ? ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: rows.length,
                  onReorderItem: (from, to) =>
                      p.personal!.reorder(mix, from, to),
                  itemBuilder: (_, i) => KeyedSubtree(
                    key: ValueKey(rows[i].url),
                    child: row(
                      rows,
                      rows[i],
                      compact: !columns,
                      mix: mix,
                      dragIndex: i,
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (_, i) => row(
                    rows,
                    rows[i],
                    compact: !columns,
                    history: history,
                    mix: mix,
                    multi: inSelect,
                  ),
                ),
        ),
      ],
    );
  }

  Widget row(
    List<Song> rows,
    Song s, {
    bool compact = false,
    bool history = false,
    Mix? mix,
    int? dragIndex,
    bool multi = false,
    bool queued = false,
  }) {
    final playing = p.song?.url == s.url;
    final song = p.lib?.files[s.url] ?? s;
    final heard = history ? p.personal!.history[s.url] : null;
    void tap() {
      if (multi) {
        if (!s.folder) {
          if (!selection.add(s.url)) selection.remove(s.url);
          update();
        }
        return;
      }
      if (s.folder) {
        crumbs.add(s);
        load();
      } else {
        if (queued) {
          p.jump(s.url);
        } else {
          p.select(rows, s);
        }
      }
    }

    Future<void> menu(Offset at) async {
      final a = await showMenu<int>(
        context: context,
        position: RelativeRect.fromLTRB(at.dx, at.dy, 0, 0),
        items: [
          const PopupMenuItem(value: 0, child: Text('播放')),
          if (!playing) const PopupMenuItem(value: 6, child: Text('下一首播放')),
          if (!playing) const PopupMenuItem(value: 7, child: Text('添加到队列末尾')),
          if (queued) const PopupMenuItem(value: 8, child: Text('从队列移除')),
          PopupMenuItem(value: 2, child: Text(isLiked(s) ? '取消收藏' : '收藏')),
          const PopupMenuItem(value: 3, child: Text('添加到歌单')),
          if (mix != null) const PopupMenuItem(value: 4, child: Text('从歌单移除')),
          if (history) const PopupMenuItem(value: 5, child: Text('移除播放记录')),
          if (p.lib!.files.containsKey(s.url) && p.lib!.current != s.url)
            const PopupMenuItem(value: 1, child: Text('删除缓存')),
        ],
      );
      if (!mounted) return;
      if (a == 6 || a == 7) enqueue([song], a == 6);
      if (a == 8) await p.removeQueued(s.url);
      if (a == 2) toggleLike(s);
      if (a == 3) await addToMix([song]);
      if (a == 4 && mix != null) p.personal!.remove(mix, s.url);
      if (a == 5) p.personal!.forget(s.url);
      if (a == 0) tap();
      if (a == 1) {
        p.lib!.remove(s);
        update();
      }
    }

    return Material(
      color: playing ? c.primary.withValues(alpha: .1) : Colors.transparent,
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: tap,
        onSecondaryTapDown: s.folder || multi
            ? null
            : (d) => menu(d.globalPosition),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
          child: Row(
            children: [
              Expanded(
                flex: 5,
                child: Row(
                  children: [
                    if (multi && !s.folder)
                      Checkbox(
                        value: selection.contains(s.url),
                        onChanged: (_) => tap(),
                      )
                    else if (dragIndex != null)
                      ReorderableDragStartListener(
                        index: dragIndex,
                        child: SizedBox(
                          width: 30,
                          height: 42,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Icon(
                              Icons.drag_handle_rounded,
                              size: 20,
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    s.folder
                        ? SizedBox.square(
                            dimension: 42,
                            child: Icon(
                              Icons.folder_rounded,
                              color: c.primary,
                              size: 35,
                            ),
                          )
                        : art(song, 42),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          text(
                            song.label,
                            14,
                            true,
                            playing ? c.primary : null,
                          ),
                          if (!s.folder && (song.artist.isNotEmpty || compact))
                            text(
                              heard != null && compact
                                  ? '${whenPlayed(heard.at)} · ${heard.count} 次'
                                  : song.artist.isEmpty
                                  ? song.format
                                  : song.artist,
                              12,
                              false,
                              c.onSurfaceVariant,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
              if (s.folder)
                const Icon(Icons.chevron_right_rounded)
              else ...[
                if (wide && !compact) ...[
                  Expanded(
                    flex: 3,
                    child: text(
                      heard != null
                          ? whenPlayed(heard.at)
                          : song.album.isEmpty
                          ? '—'
                          : song.album,
                      13,
                      false,
                      c.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(
                    width: 88,
                    child: text(
                      heard == null ? song.format : '${heard.count}',
                      12,
                    ),
                  ),
                  SizedBox(
                    width: 54,
                    child: text(
                      song.seconds > 0 ? clock(song.seconds) : '—',
                      13,
                    ),
                  ),
                ],
                if (!multi) ...[
                  heart(s),
                  Builder(
                    builder: (ctx) => button(
                      Icons.more_horiz_rounded,
                      '更多',
                      () => menu(
                        (ctx.findRenderObject() as RenderBox).localToGlobal(
                          Offset.zero,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget queuePanel() => Material(
    color: c.surfaceContainerLow,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 14, top: 6, bottom: 6),
          child: Row(
            children: [
              Expanded(child: text('播放队列 · ${p.queue.length}', 16, true)),
              button(Icons.my_location_rounded, '定位当前歌曲', locate),
              button(
                Icons.playlist_add_rounded,
                '添加到歌单',
                () => addToMix(p.queue),
              ),
              button(Icons.delete_outline_rounded, '清空队列', () async {
                if (await confirm('清空队列并停止播放？', '清空') && mounted) {
                  await p.clearQueue();
                }
              }),
              button(Icons.close, '关闭', openQueue),
            ],
          ),
        ),
        Expanded(
          child: ReorderableListView.builder(
            scrollController: queueScroll,
            itemExtent: 68,
            buildDefaultDragHandles: false,
            itemCount: p.queue.length,
            onReorderItem: (from, to) => p.editQueue((q) => q.move(from, to)),
            itemBuilder: (_, i) => KeyedSubtree(
              key: ValueKey(p.queue[i].url),
              child: row(
                p.queue,
                p.queue[i],
                compact: true,
                queued: true,
                dragIndex: i,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget playButton() => IconButton.filled(
    tooltip: p.playing ? '暂停' : '播放',
    onPressed: p.toggle,
    icon: Icon(
      p.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      size: 30,
    ),
  );
  Widget controls() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      button(modes[p.mode], '播放模式', nextMode),
      button(Icons.skip_previous_rounded, '上一首', () => p.step(-1), 27),
      playButton(),
      button(Icons.skip_next_rounded, '下一首', () => p.step(1), 27),
      button(Icons.queue_music_rounded, '播放队列', openQueue),
    ],
  );
  Widget progress() {
    final d = p.loaded
        ? p.player.state.duration.inMilliseconds
        : (p.song?.seconds ?? 0) * 1000;
    return Row(
      children: [
        text(clock(p.position.inSeconds), 11),
        Expanded(
          child: Slider(
            value: d == 0 ? 0 : (p.position.inMilliseconds / d).clamp(0, 1),
            onChanged: (v) {
              if (d <= 0) return;
              final value = Duration(milliseconds: (d * v).round());
              if (p.loaded) {
                p.player.seek(value);
              } else {
                p.saved = value;
                p.persist();
                update();
              }
            },
          ),
        ),
        text(clock(d ~/ 1000), 11),
      ],
    );
  }

  Widget info(double scale) => InkWell(
    borderRadius: BorderRadius.circular(10),
    onTap: expand,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        art(p.song, scale),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              text(p.song!.label, 15, true),
              text(
                p.song!.artist.isEmpty ? p.song!.format : p.song!.artist,
                12,
                false,
                c.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ],
    ),
  );
  Widget bar() => Container(
    margin: wide ? EdgeInsets.zero : const EdgeInsets.all(8),
    padding: EdgeInsets.symmetric(
      horizontal: wide ? 28 : 10,
      vertical: wide ? 6 : 10,
    ),
    decoration: BoxDecoration(
      color: c.surfaceContainer,
      borderRadius: BorderRadius.circular(wide ? 0 : 20),
    ),
    child: Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(child: info(wide ? 56 : 42)),
              const SizedBox(width: 4),
              heart(p.song!),
            ],
          ),
        ),
        if (wide) ...[
          Expanded(
            flex: 2,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                controls(),
                SizedBox(height: 32, child: progress()),
              ],
            ),
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Icon(Icons.volume_up_outlined, size: 20),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Slider(
                      value: p.player.state.volume.clamp(0, 100),
                      max: 100,
                      onChanged: (v) {
                        p.player.setVolume(v);
                        update();
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else ...[
          playButton(),
          button(Icons.queue_music, '播放队列', openQueue),
        ],
      ],
    ),
  );
  bool showLyrics = true;
  void seekLine(Duration position) {
    if (p.loaded) {
      p.player.seek(position);
    } else {
      p.saved = position;
      p.persist();
      update();
    }
  }

  String? artKey;
  Widget immersive() {
    final s = p.song!, f = p.lib!.cover(s);
    final key = f.existsSync() ? f.path : '';
    if (artKey != key) {
      artKey = key;
      if (key.isEmpty) {
        tone = null;
      } else {
        ColorScheme.fromImageProvider(provider: FileImage(f)).then((v) {
          if (key == artKey) {
            tone = v.primary;
            update();
          }
        });
      }
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              (tone ?? c.primary).withValues(alpha: .34),
              c.surface,
            ),
            c.surface,
          ],
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              button(Icons.keyboard_arrow_down_rounded, '收起', expand, 30),
              const Spacer(),
              heart(s),
              button(
                Icons.playlist_add_rounded,
                '添加到歌单',
                () => addToMix([p.lib?.files[s.url] ?? s]),
                25,
              ),
              if (p.lyrics.lines.isNotEmpty)
                button(
                  showLyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
                  showLyrics ? '隐藏歌词' : '显示歌词',
                  () {
                    showLyrics = !showLyrics;
                    update();
                  },
                  24,
                ),
              if (p.loadingLyrics && p.lyrics.lines.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              const SizedBox(width: 12),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final hasLyrics = showLyrics && p.lyrics.lines.isNotEmpty;
                final split = box.maxWidth >= 740;
                final side = (split ? box.maxWidth * .31 : box.maxWidth * .76)
                    .clamp(0.0, 360.0);
                final cover = AnimatedSwitcher(
                  duration: const Duration(milliseconds: 340),
                  child: KeyedSubtree(
                    key: ValueKey(s.url),
                    child: art(s, side),
                  ),
                );
                final subtitle = [
                  s.artist,
                  s.album,
                ].where((i) => i.isNotEmpty).join(' · ');
                final details = Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    text(s.label, 23, true),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      text(subtitle),
                    ],
                    const SizedBox(height: 16),
                    progress(),
                    controls(),
                  ],
                );
                if (!hasLyrics) {
                  return Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: split
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                cover,
                                const SizedBox(width: 46),
                                SizedBox(width: 310, child: details),
                              ],
                            )
                          : Column(
                              children: [
                                cover,
                                const SizedBox(height: 30),
                                details,
                              ],
                            ),
                    ),
                  );
                }
                final lyrics = LyricView(
                  key: ValueKey(s.url),
                  lyrics: p.lyrics,
                  position: p.position,
                  seek: seekLine,
                  compact: !split,
                );
                if (split) {
                  final width = (box.maxWidth * .36).clamp(270.0, 410.0);
                  final edge = (box.maxWidth * .06).clamp(20.0, 100.0);
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1440),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(edge, 0, edge, 24),
                        child: Row(
                          children: [
                            SizedBox(
                              width: width,
                              child: SingleChildScrollView(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    art(
                                      s,
                                      side.clamp(
                                        0.0,
                                        (box.maxHeight - 215).clamp(
                                          140.0,
                                          360.0,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 24),
                                    details,
                                  ],
                                ),
                              ),
                            ),
                            SizedBox(width: edge),
                            Expanded(child: lyrics),
                          ],
                        ),
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                  child: Column(
                    children: [
                      if (box.maxHeight > 300)
                        InkWell(
                          onTap: () {
                            showLyrics = false;
                            update();
                          },
                          child: Row(
                            children: [
                              art(s, 54),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    text(s.label, 18, true),
                                    if (subtitle.isNotEmpty) text(subtitle, 13),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      Expanded(child: lyrics),
                      progress(),
                      controls(),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

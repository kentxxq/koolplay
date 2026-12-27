import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'library.dart';
import 'playback.dart';
import 'vault.dart';
import 'lyric_view.dart';
import 'my_music.dart';
part 'personal_view.dart';
part 'settings_view.dart';
part 'track_view.dart';
part 'player_view.dart';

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

enum HomeTab {
  music('音乐', Icons.library_music_outlined),
  search('搜索', Icons.search_rounded),
  settings('设置', Icons.tune_rounded);

  const HomeTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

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
  final search = TextEditingController();
  String lastKeyword = '';
  Timer? searchTimer;
  int searchRevision = 0;
  final remoteRows = <String, Song>{};
  final offsets = <MusicSource, int>{};
  final failedSources = <MusicSource>{};
  bool querying = false;

  HomeTab page = HomeTab.music;
  int revision = 0;
  bool showLyrics = true;
  String? artKey;
  bool likedOpen = false;
  Mix? opened;
  final selection = <String>{};
  bool selecting = false;
  void stopSelecting() {
    selecting = false;
    selection.clear();
  }

  bool busy = false, full = false, queue = false, wide = false;
  String? error;
  List<Song> items = [], crumbs = [];
  late ColorScheme c;
  Color? tone;
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    search.addListener(searchChanged);
    lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        p.persist();
        await p.flush();
        await p.player.stop();
        await p.lib?.close();
        await p.db.close();
        return AppExitResponse.exit;
      },
      onPause: () {
        p.persist();
        unawaited(p.flush());
      },
    );
  }

  @override
  void dispose() {
    queueScroll.dispose();
    lifecycle.dispose();
    searchTimer?.cancel();
    search.dispose();
    super.dispose();
  }

  void update() {
    if (mounted) setState(() {});
  }

  Future<void> load() async {
    final n = ++revision;
    busy = true;
    error = null;

    items = [];
    update();
    try {
      final rows = await p.browse(crumbs.lastOrNull?.url ?? '');
      if (n == revision) items = rows;
    } catch (_) {
      if (n == revision) {
        error = '无法连接音乐源，请重试';
      }
    }
    if (n == revision) {
      busy = false;
      update();
    }
  }

  void go(HomeTab tab) {
    FocusManager.instance.primaryFocus?.unfocus();
    revision++;
    busy = false;
    stopSelecting();
    opened = null;
    page = tab;
    queue = false;
    full = false;
    error = null;
    likedOpen = false;
    crumbs.clear();
    search.clear();
    items = [];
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
  Widget nav(HomeTab tab) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 14),
    child: ListTile(
      selected: tab == page && !full,
      selectedTileColor: c.primary.withValues(alpha: .11),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(tab.icon),
      title: text(tab.label, 15, true),
      onTap: () => go(tab),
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
          nav(HomeTab.music),
          nav(HomeTab.search),
          const Spacer(),
          nav(HomeTab.settings),
          const SizedBox(height: 20),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    c = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    wide =
        size.width - MediaQuery.paddingOf(context).horizontal >= 820 &&
        size.height >= 500;
    final short = size.height - keyboard < 450;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (page == HomeTab.music) p.toggle();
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
              likedOpen = false;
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
                  !likedOpen &&
                  opened == null &&
                  (page != HomeTab.search || crumbs.isEmpty),
              onPopInvokedWithResult: (didPop, result) {
                if (didPop) return;
                if (queue) {
                  openQueue();
                } else if (full) {
                  expand();
                } else if (selecting) {
                  stopSelecting();
                  update();
                } else if (opened != null || likedOpen) {
                  likedOpen = false;
                  opened = null;
                  update();
                } else {
                  crumbs.removeLast();
                  load();
                }
              },
              child: Scaffold(
                body: SafeArea(
                  left: false,
                  right: false,
                  bottom: wide || full,
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          Expanded(
                            child: SafeArea(
                              top: false,
                              bottom: false,
                              child: Column(
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        if (wide && !full) side(),
                                        Expanded(
                                          child: full ? immersive() : body(),
                                        ),
                                        if (queue &&
                                            wide &&
                                            MediaQuery.sizeOf(context).width >=
                                                990)
                                          SizedBox(width: 310, child: panel),
                                      ],
                                    ),
                                  ),
                                  if (p.problem != null && keyboard == 0)
                                    ListTile(
                                      title: text(p.problem!),
                                      trailing: button(Icons.close, '关闭', () {
                                        p.problem = null;
                                        update();
                                      }),
                                    ),
                                  if (!full &&
                                      p.song != null &&
                                      keyboard == 0 &&
                                      (!short || page != HomeTab.search))
                                    bar(),
                                ],
                              ),
                            ),
                          ),
                          if (!wide && !full && !(short && keyboard > 0))
                            NavigationBar(
                              height: 64,
                              selectedIndex: page.index,
                              onDestinationSelected: (i) =>
                                  go(HomeTab.values[i]),
                              destinations: [
                                for (final tab in HomeTab.values)
                                  NavigationDestination(
                                    icon: Icon(tab.icon),
                                    label: tab.label,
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
                            child: Material(
                              color: c.surface,
                              child: SafeArea(top: false, child: panel),
                            ),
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

  String get title => switch (page) {
    HomeTab.music when likedOpen => '我喜欢的音乐',
    HomeTab.music => opened?.name ?? page.label,
    HomeTab.search when search.text.isEmpty =>
      crumbs.lastOrNull?.label ?? page.label,
    _ => page.label,
  };
  bool get browsing =>
      page == HomeTab.search && crumbs.isNotEmpty && search.text.isEmpty;
  bool get typing =>
      page == HomeTab.search && MediaQuery.viewInsetsOf(context).bottom > 0;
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
        if (!typing) ...[
          Row(
            children: [
              if (page == HomeTab.music && (opened != null || likedOpen))
                button(Icons.arrow_back_ios_new_rounded, '返回歌单', () {
                  likedOpen = false;
                  opened = null;
                  stopSelecting();
                  update();
                }),
              if (browsing)
                button(Icons.arrow_back_ios_new_rounded, '返回', () {
                  stopSelecting();
                  crumbs.removeLast();
                  load();
                }),
              Expanded(child: text(title, 26, true)),
              if (page == HomeTab.music && opened != null) mixMenu(opened!),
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
              if (browsing)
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
          SizedBox(height: MediaQuery.sizeOf(context).height < 450 ? 4 : 18),
        ],
        if (busy || p.working) const LinearProgressIndicator(),
        if (p.progress != null) text(p.progress!, 13),
        if (error != null)
          Padding(
            padding: const EdgeInsets.all(10),
            child: Text(error!, style: TextStyle(color: c.error)),
          ),
        Expanded(
          child: switch (page) {
            HomeTab.settings => settings(),
            HomeTab.search => searchPage(),
            HomeTab.music =>
              p.personal == null
                  ? Center(
                      child: TextButton(
                        onPressed: () => go(HomeTab.settings),
                        child: const Text('打开设置'),
                      ),
                    )
                  : myPage(),
          },
        ),
      ],
    ),
  );
}

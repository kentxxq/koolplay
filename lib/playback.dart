import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'play_queue.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'library.dart';
import 'lyrics.dart';
import 'my_music.dart';

const bridge = MethodChannel('koolplay/system');

class Controls extends BaseAudioHandler {
  final Playback app;
  Controls(this.app);
  @override
  Future<void> play() => app.resume();
  @override
  Future<void> pause() => app.player.pause();
  @override
  Future<void> stop() async {
    await pause();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) => app.player.seek(position);
  @override
  Future<void> skipToNext() => app.step(1);
  @override
  Future<void> skipToPrevious() => app.step(-1);
}

Future<(Song, String?)> metadata(Song s, String path, String art) async {
  return Isolate.run(() {
    String? embedded;
    try {
      final m = readMetadata(File(path), getImage: true);
      embedded = m.lyrics;
      s.title = m.title ?? '';
      s.artist = m.artist ?? '';
      s.album = m.album ?? '';
      s.seconds = m.duration?.inSeconds ?? 0;
      if (m.pictures.isNotEmpty) {
        File(art).writeAsBytesSync(m.pictures.first.bytes);
      }
    } catch (_) {}
    return (s, embedded);
  });
}

class Playback extends ChangeNotifier {
  late final player = Player();
  final secure = const FlutterSecureStorage();
  late final Store db;
  late final Directory dir;
  Library? lib;
  MyMusic? personal;
  final counter = PlayCounter();
  void saveFailed() {
    problem = '无法保存我的音乐，请检查本地存储空间';
    notifyListeners();
  }

  int cacheLimit = 5 * 1073741824;
  SMTCWindows? smtc;
  Controls? controls;
  AudioSession? session;
  final order = PlayQueue();
  List<Song> get queue => order.items;
  int get index => order.index;
  int get mode => order.mode;
  bool loaded = false;
  Duration saved = Duration.zero;
  String? problem;
  Song? get song => queue.elementAtOrNull(index);
  Duration get position => loaded ? player.state.position : saved;
  bool get playing => player.state.playing;
  Future<void> init() async {
    dir = await (await getApplicationSupportDirectory()).create(
      recursive: true,
    );
    db = Store(File('${dir.path}/library.db'));
    await db.setup();
    cacheLimit = await db.read('limit') ?? cacheLimit;
    for (final f in dir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.part'),
    )) {
      f.deleteSync();
    }
    if (Platform.isWindows) {
      try {
        await SMTCWindows.initialize();
        smtc = SMTCWindows();
        smtc!.buttonPressStream.listen((e) => command(e.name));
      } catch (_) {
        problem = "系统媒体控制不可用";
      }
    } else {
      controls = await AudioService.init<Controls>(
        builder: () => Controls(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.kentxxq.koolplay.play',
          androidNotificationChannelName: 'KoolPlay',
          androidNotificationOngoing: true,
        ),
      );
      session = await AudioSession.instance;
      await session!.configure(const AudioSessionConfiguration.music());
      session!.becomingNoisyEventStream.listen((_) {
        player.pause();
      });
      bool wasPlaying = false;
      session!.interruptionEventStream.listen((e) {
        if (e.begin) {
          wasPlaying = playing;
          player.pause();
        } else if (wasPlaying && e.type != AudioInterruptionType.unknown) {
          resume();
        }
      });
    }
    try {
      final raw = await secure.read(key: 'webdav');
      if (raw != null) {
        final a = jsonDecode(raw);
        await connect(Dav(a[0], a[1], a[2]), restore: true);
      }
    } catch (_) {
      problem = '无法读取连接，请重新配置';
    }
    player.stream.playing.listen((value) {
      if (value) _preload();
      sync();
    });
    player.stream.position.listen((d) {
      if (loaded) {
        if (song != null && counter.observe(generation, d, playing: playing)) {
          personal?.record(lib?.files[song!.url] ?? song!);
        }
        notifyListeners();
        if (d.inSeconds != last) {
          last = d.inSeconds;
          if (last % 3 == 0) persist();
          timeline();
        }
      }
    });
    player.stream.duration.listen((d) {
      final current = song;
      if (loaded &&
          current != null &&
          d.inSeconds > 0 &&
          current.seconds == 0) {
        current.seconds = d.inSeconds;
        personal?.updateTags(current);
        persist();
        notifyListeners();
      }
    });
    player.stream.completed.listen((v) {
      if (v && loaded) step(1, auto: true);
    });
    player.stream.error.listen((_) {
      problem = '播放失败，请检查网络或文件格式';
      notifyListeners();
    });
    if (Platform.isIOS) {
      bridge.setMethodCallHandler((call) async {
        if (call.method == 'list') {
          final a = call.arguments as Map;
          final items = await browse(a['path']);
          return items
              .map(
                (s) => {
                  'title': s.label,
                  'url': s.url,
                  'folder': s.folder,
                  'artist': s.artist,
                },
              )
              .toList();
        }
        if (call.method == 'select') {
          final a = call.arguments as Map;
          final items = await browse(a['path']);
          await select(items, items.firstWhere((s) => s.url == a['url']));
          return loaded;
        } else {
          await command(call.method);
        }
        return true;
      });
      await bridge.invokeMethod('ready');
    }
    sync();
  }

  int last = -1;
  Future<List<Song>> browse(String path) async {
    final l = lib;
    if (l == null) return [];
    if (path == 'cache') return l.files.values.toList().reversed.toList();
    final items = await l.dav.list(path.isEmpty ? l.dav.root.toString() : path);
    final resolved = items.map((s) {
      final cached = l.files[s.url];
      if (cached != null) {
        cached.lyricUrl = s.lyricUrl;
        cached.lyricVersion = s.lyricVersion;
      }
      return cached != null &&
              cached.version == s.version &&
              (s.bytes == 0 || s.bytes == cached.bytes)
          ? cached
          : s;
    }).toList();
    personal?.syncRemote(resolved);
    return resolved;
  }

  Future<void> connect(Dav d, {bool restore = false}) async {
    if (!restore) {
      await secure.write(
        key: 'webdav',
        value: jsonEncode([d.root.toString(), d.user, d.password]),
      );
    }
    loaded = false;
    generation++;
    await player.stop();
    await personal?.flush();
    await lib?.close();
    final l = Library(dir, db, d, readTags);
    await l.init();
    final collection = MyMusic(db, d.id, notifyListeners, saveFailed);
    await collection.init();
    lib = l;
    personal = collection;
    final state = await db.read('queue${d.id}');
    order.restore(state);
    saved = Duration(milliseconds: state?[2] ?? 0);
    problem = null;
    unawaited(_lyrics(song, generation));
    sync();
  }

  Future<void> readTags(Song? s) async {
    final l = lib!;
    if (s == null) return;
    final (tagged, embedded) = await metadata(
      s,
      l.file(s).path,
      l.cover(s).path,
    );
    if (lib != l || !l.files.containsKey(s.url)) return;
    l.files[s.url] = tagged;
    personal?.updateTags(tagged);
    if (embedded != null && embedded.trim().isNotEmpty) {
      _accept(l, tagged, embedded, false);
    }
    if (song?.url == s.url && _raw.isNotEmpty) _saveLyrics(l, tagged);
    order.items = [
      for (final q in queue)
        if (q.url == s.url) tagged else q,
    ];
    l.save();
    if (song?.url == s.url) _preload();
    persist();
    sync();
  }

  void persist() {
    if (lib != null) {
      unawaited(
        db.save('queue${lib!.dav.id}', order.snapshot(position.inMilliseconds)),
      );
    }
  }

  Future<void> command(String cmd) async {
    switch (cmd) {
      case 'next':
        await step(1);
      case 'previous':
        await step(-1);
      case 'play':
        await resume();
      case 'toggle':
        await toggle();
      case 'pause':
      case 'stop':
        await player.pause();
    }
  }

  Future<void> select(List<Song> items, Song s) async {
    final files = lib?.files;
    Song resolve(Song item) {
      final cached = files?[item.url];
      if (cached != null &&
          (item.version.isEmpty || cached.version == item.version) &&
          (item.bytes == 0 || cached.bytes == item.bytes)) {
        return cached;
      }
      return item;
    }

    if (s.folder || !items.any((i) => i.url == s.url)) return;
    order.replace(items.map(resolve), s.url);
    await start();
  }

  Future<void> toggle() => playing ? player.pause() : resume();
  Future<void> resume() async {
    if (!loaded) {
      await start(offset: saved);
      return;
    }
    await session?.setActive(true);
    await player.play();
  }

  Future<void> step(int delta, {bool auto = false}) async {
    if (queue.isEmpty) return;
    order.step(delta, auto: auto);
    await start();
  }

  void _preload() {
    if (loaded && playing) lib?.preload(order.upcoming);
  }

  void editQueue(void Function(PlayQueue) edit) {
    edit(order);
    _preload();
    persist();
    notifyListeners();
  }

  Future<void> jump(String url) async {
    final i = queue.indexWhere((s) => s.url == url);
    if (i < 0) return;
    order.index = i;
    await start();
  }

  Future<void> removeQueued(String url) async {
    if (song?.url != url) {
      editQueue((q) => q.remove(url));
      return;
    }
    if (queue.length == 1) return clearQueue();
    final resume = playing;
    order.remove(url);
    loaded = false;
    saved = Duration.zero;
    persist();
    await start(play: resume);
  }

  Future<void> clearQueue() async {
    generation++;
    loaded = false;
    saved = Duration.zero;
    order.replace([], '');
    lib?.stopPreload();
    lib?.current = null;
    lyrics = Lyrics.empty;
    loadingLyrics = false;
    persist();
    sync();
    await player.stop();
  }

  Lyrics lyrics = Lyrics.empty;
  String _raw = '';
  bool _external = false;
  bool loadingLyrics = false;
  void _saveLyrics(Library l, Song s) {
    if (l.closed || !l.files.containsKey(s.url)) return;
    try {
      l
          .lyricFile(s)
          .writeAsStringSync(
            jsonEncode([
              s.version,
              _external ? s.lyricUrl : null,
              _external ? s.lyricVersion : '',
              _raw,
            ]),
          );
    } on FileSystemException {
      /* 歌词写入失败不影响播放 */
    }
  }

  void _accept(Library l, Song s, String raw, bool external) {
    if (l != lib ||
        l.closed ||
        song?.url != s.url ||
        song?.version != s.version) {
      return;
    }
    final parsed = Lyrics.parse(raw);
    if (parsed.lines.isEmpty ||
        (!parsed.timed && lyrics.timed) ||
        (!external && _external && parsed.timed == lyrics.timed)) {
      return;
    }
    lyrics = parsed;
    _raw = raw;
    _external = external;
    _saveLyrics(l, s);
    notifyListeners();
  }

  Future<void> _lyrics(Song? s, int n) async {
    lyrics = Lyrics.empty;
    _raw = '';
    _external = false;
    loadingLyrics = false;
    final l = lib;
    if (s == null || l == null) return;
    bool current = false;
    final f = l.lyricFile(s);
    if (f.existsSync()) {
      try {
        final data = jsonDecode(f.readAsStringSync());
        if (data[0] == s.version) {
          _raw = data[3];
          _external = data[1] != null;
          lyrics = Lyrics.parse(_raw);
          current =
              _external && s.lyricUrl == data[1] && s.lyricVersion == data[2];
        }
      } catch (_) {
        /* 忽略损坏的缓存 */
      }
    }
    loadingLyrics = !current && s.lyricUrl != null;
    notifyListeners();
    try {
      if (loadingLyrics) {
        try {
          final raw = await l.fetchLyric(s.lyricUrl!);
          if (n != generation) return;
          _accept(l, s, raw, true);
        } catch (_) {
          /* 离线时保留已有歌词 */
        }
      }
      if (n == generation &&
          !lyrics.timed &&
          l.files.containsKey(s.url) &&
          _raw.isEmpty) {
        final path = l.file(s).path;
        final embedded = await Isolate.run(
          () => readMetadata(File(path), getImage: false).lyrics,
        );
        if (n == generation && embedded != null) _accept(l, s, embedded, false);
      }
    } catch (_) {
      /* 没有可读的内嵌歌词 */
    } finally {
      if (n == generation) {
        loadingLyrics = false;
        notifyListeners();
      }
    }
  }

  int generation = 0;
  Future<void> start({
    Duration offset = Duration.zero,
    bool play = true,
  }) async {
    final s = song;
    if (s == null) return;
    final n = ++generation;
    lyrics = Lyrics.empty;
    _raw = "";
    _external = false;
    loadingLyrics = true;
    loaded = false;
    saved = offset;
    problem = null;
    notifyListeners();
    try {
      await player.stop();
      await session?.setActive(true);
      if (n != generation) return;
      final uri = lib!.open(s);
      unawaited(_lyrics(s, n));
      await player.open(Media(uri), play: false);
      if (n != generation) return;
      if (offset > Duration.zero) await player.seek(offset);
      loaded = true;
      if (player.state.duration.inSeconds > 0 && s.seconds == 0) {
        s.seconds = player.state.duration.inSeconds;
        personal?.updateTags(s);
      }
      if (play) await player.play();
      if (n != generation) return;
      _preload();
      persist();
      sync();
    } catch (_) {
      problem = '无法播放，请检查连接';
      notifyListeners();
    }
  }

  void timeline() {
    final ms = player.state.duration.inMilliseconds;
    if (ms > 0) {
      smtc?.updateTimeline(
        PlaybackTimeline(
          startTimeMs: 0,
          endTimeMs: ms,
          positionMs: position.inMilliseconds.clamp(0, ms),
          minSeekTimeMs: 0,
          maxSeekTimeMs: ms,
        ),
      );
    }
  }

  void sync() {
    notifyListeners();
    final s = song;
    if (s == null || lib == null) {
      smtc?.setPlaybackStatus(PlaybackStatus.stopped);
      controls?.mediaItem.add(null);
      controls?.playbackState.add(PlaybackState());
      if (Platform.isIOS && lib != null) {
        bridge.invokeMethod('state', {
          'title': '',
          'artist': '',
          'playing': false,
          'cover': '',
        });
      }
      return;
    }
    final art = lib!.cover(s);
    smtc?.updateMetadata(
      MusicMetadata(
        title: s.label,
        artist: s.artist,
        album: s.album,
        thumbnail: art.existsSync() ? art.uri.toString() : null,
      ),
    );
    smtc?.setPlaybackStatus(
      playing ? PlaybackStatus.playing : PlaybackStatus.paused,
    );
    controls?.mediaItem.add(
      MediaItem(
        id: s.url,
        title: s.label,
        artist: s.artist,
        album: s.album,
        duration: player.state.duration,
        artUri: art.existsSync() ? art.uri : null,
      ),
    );
    controls?.playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: {MediaAction.seek},
        processingState: AudioProcessingState.ready,
        playing: playing,
        updatePosition: position,
      ),
    );
    if (Platform.isIOS) {
      bridge.invokeMethod('state', {
        'title': s.label,
        'artist': s.artist,
        'playing': playing,
        'cover': art.existsSync() ? art.path : '',
      });
    }
  }
}

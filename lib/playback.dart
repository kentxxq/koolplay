import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:dio/dio.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'audio_files.dart';
import 'library.dart';
import 'lyrics.dart';
import 'my_music.dart';
import 'play_queue.dart';
import 'vault.dart';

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

class Playback extends ChangeNotifier {
  late final player = Player();
  final secure = const FlutterSecureStorage();
  late final Store db;
  late final Directory dir;
  AudioFiles? lib;
  MyMusic? get personal => vault?.music;
  final counter = PlayCounter();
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
  Song? get song => order.current;
  Duration get position => loaded ? player.state.position : saved;
  bool get playing => player.state.playing;
  Future<void> init() async {
    dir = await (await getApplicationSupportDirectory()).create(
      recursive: true,
    );
    db = Store(File('${dir.path}/library.db'));
    await db.setup();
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
      final key = await db.read('storage');
      final v = await openVault(await serverFor(key), restore: true);
      await activate(v);
    } catch (_) {
      problem = '无法打开音乐库，请在设置中重新连接';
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

  Vault? get vault => lib?.vault;
  bool get cloud => vault?.cloud != null;
  bool working = false;
  String? progress;
  Timer? _saveTimer;
  Timer? _retryTimer;
  bool _dirty = false;
  Future<void>? _saving;
  Future<Vault> openVault(Dav? server, {bool restore = false}) async {
    final root = server == null
        ? Directory('${dir.path}/koolplay-lib')
        : Directory('${dir.path}/cache/${server.id}');
    final v = Vault(db, root, server, notifyListeners);
    try {
      await v.open(
        (id) => secure.read(key: 'source:$id'),
        allowOffline: restore,
      );
      return v;
    } catch (_) {
      v.close();
      rethrow;
    }
  }

  Future<void> activate(Vault v) async {
    final l = AudioFiles(v, readTags);
    await l.init();
    generation++;
    loaded = false;
    if (lib != null) await player.stop();
    _saveTimer?.cancel();
    _retryTimer?.cancel();
    await lib?.close();
    lib = l;
    _dirty = false;
    order.restore(v.queue);
    saved = Duration(milliseconds: v.queue?[2] ?? 0);
    problem = v.offline ? '云端离线，仅可播放已缓存歌曲' : null;
    if (v.pending.isNotEmpty) scheduleCleanup();
    unawaited(_lyrics(song, generation));
    sync();
  }

  void scheduleCleanup() {
    _retryTimer?.cancel();
    final v = vault;
    if (v == null || v.pending.isEmpty || !v.writable) {
      return;
    }
    _retryTimer = Timer(const Duration(seconds: 30), () async {
      if (v != vault) return;
      if (!working && _saving == null) await v.cleanup(lib?.current);
      if (v == vault) scheduleCleanup();
    });
  }

  Future<bool> perform(Future<void> Function() action) async {
    if (working) {
      problem = '请等待当前操作完成';
      notifyListeners();
      return false;
    }
    working = true;
    problem = null;
    notifyListeners();
    try {
      await _saving;
      await action();
      return true;
    } catch (e) {
      problem = e is DioException && e.response?.statusCode == 412
          ? '云端数据已变更，请重新打开音乐库'
          : e is FormatException &&
                e.message.isNotEmpty &&
                e.message.startsWith('需要')
          ? e.message
          : '操作失败，请检查连接、读写权限或存储空间后重试';
      return false;
    } finally {
      working = false;
      progress = null;
      if (_dirty) persist();
      notifyListeners();
    }
  }

  Future<bool> change(
    void Function() action, [
    List<Song> songs = const [],
  ]) async {
    final v = vault;
    if (v == null) return false;
    return perform(() async {
      final l = lib!;
      final removed = await v.edit(() async {
        for (final (i, s) in songs.indexed) {
          progress = '正在入库 ${i + 1}/${songs.length}';
          notifyListeners();
          await v.import(s);
        }
        action();
        v.queue = order.snapshot(position.inMilliseconds);
      }, playing: l.current);
      l.reconcile(removed);
      scheduleCleanup();
    });
  }

  Future<void> switchVault(Dav? server, bool merge) async {
    final v = await openVault(server);
    try {
      if (server != null) await v.checkWritable();
      final current = vault;
      if (merge && current != null) {
        current.queue = order.snapshot(position.inMilliseconds);
        await v.merge(current, (done, total) {
          progress = '同步中 $done/$total';
          notifyListeners();
        });
      }
      if (server != null) {
        await secure.write(
          key: 'storage:${server.id}',
          value: jsonEncode([
            server.root.toString(),
            server.user,
            server.password,
          ]),
        );
        await db.save('lastCloud', server.id);
      }
      await activate(v);
      await db.save('storage', v.id);
    } catch (_) {
      if (vault != v) v.close();
      rethrow;
    }
  }

  Future<Dav?> serverFor(String? key) async {
    if (key == null || key == 'local') return null;
    final raw = await secure.read(key: 'storage:$key');
    if (raw == null) throw StateError('无法读取存储凭据');
    final row = jsonDecode(raw);
    return Dav(row[0], row[1], row[2]);
  }

  Future<void> scan(MusicSource src) async {
    await vault!.scan(src);
    notifyListeners();
  }

  Future<void> setSource(MusicSource? previous, MusicSource? next) async {
    final v = vault!;
    if (next != null) {
      if (next.id != previous?.id && v.sources.containsKey(next.id)) {
        throw StateError('重复');
      }
      try {
        await next.connection.list(next.connection.root.toString());
        await secure.write(
          key: 'source:${next.id}',
          value: next.connection.password,
        );
      } catch (_) {
        next.connection.client.close(force: true);
        rethrow;
      }
    }
    await v.edit(() async {
      if (previous != null) v.sources.remove(previous.id);
      if (next != null) v.sources[next.id] = next;
    }, playing: lib?.current);
    previous?.connection.client.close(force: true);
    if (next != null && !next.remote) await scan(next);
    if (previous != null && previous.id != next?.id) {
      await db.save('index:${previous.id}', []);
    }
  }

  int last = -1;
  Future<List<Song>> browse(String path) async {
    final v = vault;
    if (v == null) return [];
    if (path == 'cache') {
      return cloud ? lib!.files.values.toList().reversed.toList() : [];
    }
    if (path.isEmpty) {
      return [
        Song('liked', folder: true, title: '我喜欢的音乐'),
        for (final (i, m) in v.music.mixes.indexed)
          Song('mix/$i', folder: true, title: m.name),
        for (final src in v.sources.values)
          Song(
            src.connection.root.replace(fragment: src.id).toString(),
            folder: true,
            title: src.name,
          ),
      ];
    }
    if (path == 'liked') return v.music.liked;
    if (path.startsWith('mix/')) {
      return v.music.tracks(v.music.mixes[int.parse(path.substring(4))].urls);
    }
    final folder = Song(path);
    final rows = await v.sources[folder.sourceId]!.list(folder.original);
    final owned = {
      for (final s in v.music.tracks(v.music.references)) s.url: s,
    };
    return [for (final s in rows) owned[s.url] ?? s];
  }

  Future<void> fetchExtras(Song s, int n) async {
    final v = vault!, l = lib!;
    if (!l.stored(s) || l.local || v.offline) return;
    final names = v.names(s);
    for (final (i, f) in [l.lyricFile(s), l.cover(s)].indexed) {
      if (f.existsSync()) continue;
      try {
        final r = await v.request<List<int>>(
          'GET',
          names[i + 1],
          type: ResponseType.bytes,
        );
        if (n != generation || !l.stored(s)) return;
        f.writeAsBytesSync(r.data!);
        notifyListeners();
      } catch (_) {
        /* 云端可能没有独立的歌词或封面 */
      }
    }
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
    if (vault?.writable != true) return;
    _dirty = true;
    if (_saveTimer?.isActive == true) return;
    _saveTimer = Timer(Duration(seconds: cloud ? 20 : 2), flush);
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    await _saving;
    final v = vault;
    if (v == null || !_dirty || !v.writable) {
      return;
    }
    if (working) {
      persist();
      return;
    }
    v.queue = order.snapshot(position.inMilliseconds);
    _dirty = false;
    try {
      _saving = v.commit(playing: lib?.current);
      await _saving;
    } catch (_) {
      problem = '播放数据保存失败，请检查连接或重新打开音乐库';
      notifyListeners();
    } finally {
      _saving = null;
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

    lyrics = Lyrics.empty;
    loadingLyrics = false;
    persist();
    sync();
    await player.stop();
    lib?.release();
    if (!working) await vault?.cleanup(null);
  }

  Lyrics lyrics = Lyrics.empty;
  String _raw = '';
  bool _external = false;
  bool loadingLyrics = false;
  void _saveLyrics(AudioFiles l, Song s) {
    if (l.local || l.closed || !l.files.containsKey(s.url)) return;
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

  void _accept(AudioFiles l, Song s, String raw, bool external) {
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
    await fetchExtras(s, n);
    if (n != generation) return;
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
    loadingLyrics = !l.stored(s) && !current && s.lyricUrl != null;
    notifyListeners();
    try {
      if (loadingLyrics) {
        try {
          final raw = await l.vault.source(s).fetchLyric(s.lyricUrl!);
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
      lib?.release();
      if (!working) await vault?.cleanup(null);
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

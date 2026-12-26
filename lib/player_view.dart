part of 'main.dart';

extension PlayerView on HomeState {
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
    margin: wide ? EdgeInsets.zero : const EdgeInsets.fromLTRB(8, 8, 8, 0),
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
  void seekLine(Duration position) {
    if (p.loaded) {
      p.player.seek(position);
    } else {
      p.saved = position;
      p.persist();
      update();
    }
  }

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

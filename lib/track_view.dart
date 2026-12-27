part of 'main.dart';

enum TrackAction {
  play,
  clearCache,
  like,
  addToMix,
  removeFromMix,
  next,
  append,
  dequeue,
}

extension TrackView on HomeState {
  Widget trackList(List<Song> rows, {Mix? mix, String? empty}) {
    final songs = rows.where((s) => !s.folder).toList();
    final inSelect = selecting && songs.isNotEmpty;
    final columns =
        !typing && wide && (!queue || MediaQuery.sizeOf(context).width >= 1090);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (typing)
          const SizedBox.shrink()
        else if (inSelect)
          selectionBar(songs, mix: mix)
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
              text('${songs.length} 首', 13, false, c.onSurfaceVariant),
              if (songs.isNotEmpty)
                button(Icons.checklist_rounded, '批量操作', () {
                  selecting = true;
                  update();
                }),
              if (mix != null && songs.length > 1)
                PopupMenuButton<MixSort>(
                  tooltip: '歌单排序',
                  icon: const Icon(Icons.sort_rounded),
                  onSelected: (sort) =>
                      editMusic(() => mine.sortMix(mix, sort)),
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
            ],
          ),
        const SizedBox(height: 14),
        if (columns)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(flex: 5, child: text('标题', 13, false, c.outline)),
                Expanded(flex: 3, child: text('专辑', 13, false, c.outline)),
                SizedBox(width: 88, child: text('格式', 13, false, c.outline)),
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
                    empty ?? (busy || error != null ? '' : '此目录暂无音乐'),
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
                      editMusic(() => mine.reorder(mix, from, to)),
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
    Mix? mix,
    int? dragIndex,
    bool multi = false,
    bool queued = false,
  }) {
    final playing = p.song?.url == s.url;
    final song = p.lib?.files[s.url] ?? s;
    void tap() {
      FocusManager.instance.primaryFocus?.unfocus();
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
      final a = await showMenu<TrackAction>(
        context: context,
        position: RelativeRect.fromLTRB(at.dx, at.dy, 0, 0),
        items: [
          const PopupMenuItem(value: TrackAction.play, child: Text('播放')),
          if (!playing)
            const PopupMenuItem(value: TrackAction.next, child: Text('下一首播放')),
          if (!playing)
            const PopupMenuItem(
              value: TrackAction.append,
              child: Text('添加到队列末尾'),
            ),
          if (queued)
            const PopupMenuItem(
              value: TrackAction.dequeue,
              child: Text('从队列移除'),
            ),
          PopupMenuItem(
            value: TrackAction.like,
            child: Text(isLiked(s) ? '取消收藏' : '收藏'),
          ),
          const PopupMenuItem(
            value: TrackAction.addToMix,
            child: Text('添加到歌单'),
          ),
          if (mix != null)
            const PopupMenuItem(
              value: TrackAction.removeFromMix,
              child: Text('从歌单移除'),
            ),
          if (p.cloud &&
              p.lib!.files.containsKey(s.url) &&
              p.lib!.current != s.url)
            const PopupMenuItem(
              value: TrackAction.clearCache,
              child: Text('删除缓存'),
            ),
        ],
      );
      if (!mounted) return;
      switch (a) {
        case TrackAction.next:
          enqueue([song], true);
        case TrackAction.append:
          enqueue([song], false);
        case TrackAction.dequeue:
          await p.removeQueued(s.url);
        case TrackAction.like:
          await toggleLike(s);
        case TrackAction.addToMix:
          await addToMix([song]);
        case TrackAction.removeFromMix:
          await editMusic(() => mine.remove(mix!, s.url));
        case TrackAction.play:
          tap();
        case TrackAction.clearCache:
          p.lib!.remove(s);
          update();
        case null:
          return;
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
                          if (!s.folder &&
                              (song.artist.isNotEmpty ||
                                  compact ||
                                  page == HomeTab.search))
                            text(
                              page == HomeTab.search && !queued
                                  ? [
                                      if (song.artist.isNotEmpty) song.artist,
                                      p.vault?.sources[s.sourceId]?.name ??
                                          '音乐库',
                                    ].join(' · ')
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
                      song.album.isEmpty ? '—' : song.album,
                      13,
                      false,
                      c.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(width: 88, child: text(song.format, 12)),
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

  void searchChanged() {
    final keyword = search.text.trim();
    if (keyword == lastKeyword) return;
    lastKeyword = keyword;
    searchTimer?.cancel();
    final ticket = ++searchRevision;
    remoteRows.clear();
    failedSources.clear();
    offsets.clear();
    if (keyword.isNotEmpty) {
      for (final source in p.vault?.sources.values ?? <MusicSource>[]) {
        if (source.remote) offsets[source] = 0;
      }
    }
    querying = offsets.isNotEmpty;
    if (querying) {
      searchTimer = Timer(
        const Duration(milliseconds: 320),
        () => searchServers(ticket),
      );
    }
  }

  Future<void> searchServers(int ticket) async {
    final keyword = search.text.trim();
    querying = true;
    final batch = failedSources.isEmpty
        ? offsets.keys.toList()
        : failedSources.toList();
    failedSources.clear();
    update();
    await Future.wait(
      batch.map((source) async {
        final offset = offsets[source]!;
        try {
          final (songs, more) = await (source.connection as MediaServer).page(
            keyword,
            offset,
          );
          if (!mounted || ticket != searchRevision) return;
          for (final song in songs) {
            final scoped = song.scoped(source.id);
            remoteRows[scoped.url] = scoped;
          }
          if (more) {
            offsets[source] = offset + songs.length;
          } else {
            offsets.remove(source);
          }
        } catch (_) {
          if (!mounted || ticket != searchRevision) return;
          failedSources.add(source);
        }
        update();
      }),
    );
    if (!mounted || ticket != searchRevision) return;
    querying = false;
    update();
  }

  Widget searchPage() {
    final q = search.text.trim();
    final v = p.vault;
    final local = q.isEmpty ? <Song>[] : v?.search(q) ?? <Song>[];
    final rows = q.isEmpty
        ? items
        : remoteRows.isEmpty
        ? local
        : {
            ...remoteRows,
            for (final song in local) song.url: song,
          }.values.toList();
    return Column(
      children: [
        TextField(
          controller: search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: '搜索歌曲、歌手、专辑',
            suffixIcon: search.text.isEmpty
                ? null
                : button(Icons.clear, '清除', () {
                    search.clear();
                    stopSelecting();
                    update();
                  }),
          ),
          onChanged: (_) {
            stopSelecting();
            update();
          },
        ),
        const SizedBox(height: 10),
        if (querying) const LinearProgressIndicator(),
        if (!querying && offsets.isNotEmpty)
          TextButton(
            onPressed: () => searchServers(searchRevision),
            child: Text(
              failedSources.isEmpty
                  ? '加载更多'
                  : '${failedSources.map((s) => s.name).join("、")} 查询失败，重试',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        Expanded(
          child: q.isEmpty && crumbs.isEmpty
              ? ListView(
                  children: [
                    if (v == null || v.sources.isEmpty)
                      ListTile(
                        title: const Text('添加音乐源'),
                        leading: const Icon(Icons.add),
                        onTap: () => go(HomeTab.settings),
                      ),
                    if (v != null)
                      for (final src in v.sources.values)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: text(src.name),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            crumbs.add(
                              Song(
                                src.connection.root
                                    .replace(fragment: src.id)
                                    .toString(),
                                title: src.name,
                                folder: true,
                              ),
                            );
                            load();
                          },
                        ),
                  ],
                )
              : trackList(
                  rows,
                  empty: q.isNotEmpty
                      ? (querying || failedSources.isNotEmpty ? '' : '未找到歌曲')
                      : null,
                ),
        ),
      ],
    );
  }
}

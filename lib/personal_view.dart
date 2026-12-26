part of 'main.dart';

extension PersonalView on HomeState {
  MyMusic get mine => p.personal!;
  bool isLiked(Song song) => mine.favorites.contains(song.url);
  Future<bool> editMusic(
    void Function() change, [
    List<Song> songs = const [],
  ]) async {
    final name = opened?.name;
    final ok = await p.change(change, songs);
    if (!ok && mounted && name != null) {
      opened = mine.mixes.where((m) => m.name == name).firstOrNull;
      update();
    }
    return ok && mounted;
  }

  Future<void> toggleLike(Song s) async {
    final add = !isLiked(s);
    await editMusic(() => mine.setLiked([s], add), add ? [s] : []);
  }

  Widget heart(Song s) {
    final liked = isLiked(s);
    return IconButton(
      tooltip: liked ? '取消收藏' : '收藏',
      onPressed: () => toggleLike(s),
      icon: Icon(
        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        color: liked ? const Color(0xffec6275) : c.onSurfaceVariant,
        size: 21,
      ),
    );
  }

  void message(String label) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(label),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<bool> confirm(String title, String action) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<String?> mixName([Mix? mix]) async {
    var input = mix?.name ?? '';
    final form = GlobalKey<FormState>();
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(ctx, input.trim());
        }

        return AlertDialog(
          title: Text(mix == null ? '新建歌单' : '重命名歌单'),
          content: SizedBox(
            width: 320,
            child: Form(
              key: form,
              child: TextFormField(
                autofocus: true,
                initialValue: input,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: '歌单名称',
                  counterText: '',
                ),
                onChanged: (v) => input = v,
                validator: (v) => mine.validate(v ?? '', mix),
                onFieldSubmitted: (_) => submit(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: submit,
              child: Text(mix == null ? '创建' : '保存'),
            ),
          ],
        );
      },
    );
  }

  Future<void> addToMix(List<Song> rows) async {
    final songs = [
      for (final s in rows)
        if (!s.folder) p.lib?.files[s.url] ?? s,
    ];
    if (songs.isEmpty) return;
    final single = songs.length == 1 ? songs.first.url : null;
    final target = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('添加到歌单'),
        children: [
          ListTile(
            leading: const Icon(Icons.add_rounded),
            title: const Text('新建歌单'),
            onTap: () => Navigator.pop(ctx, -1),
          ),
          for (final (i, m) in mine.mixes.indexed)
            ListTile(
              leading: mixArt(m, 40),
              title: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: text(m.name),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (single != null && m.urls.contains(single))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: c.primary,
                      ),
                    ),
                  text('${m.urls.length} 首', 12, false, c.onSurfaceVariant),
                ],
              ),
              onTap: () => Navigator.pop(ctx, i),
            ),
        ],
      ),
    );
    if (target == null || !mounted) return;
    int count = 0;
    if (target < 0) {
      final name = await mixName();
      if (name == null || !mounted) return;
      if (!await editMusic(
        () => count = mine.create(name, songs).urls.length,
        songs,
      )) {
        return;
      }
    } else {
      if (!await editMusic(
        () => count = mine.add(mine.mixes[target], songs),
        songs,
      )) {
        return;
      }
    }
    stopSelecting();
    update();
    message(count == 0 ? '歌曲已在歌单中' : '已添加 $count 首');
  }

  void playMix(Mix mix) {
    final songs = mine.tracks(mix.urls);
    if (songs.isNotEmpty) p.select(songs, songs.first);
  }

  Widget mixMenu(Mix mix) => PopupMenuButton<String>(
    tooltip: '管理歌单',
    icon: const Icon(Icons.more_horiz_rounded),
    itemBuilder: (_) => [
      if (mix.urls.isNotEmpty)
        const PopupMenuItem(value: 'play', child: Text('播放歌单')),
      const PopupMenuItem(value: 'rename', child: Text('重命名')),
      const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
    ],
    onSelected: (action) async {
      if (action == 'play') {
        playMix(mix);
      } else if (action == 'rename') {
        final name = await mixName(mix);
        if (name != null && mounted) {
          await editMusic(() => mine.rename(mix, name));
        }
      } else if (await confirm('删除歌单「${mix.name}」？', '删除') && mounted) {
        if (opened == mix) {
          opened = null;
          stopSelecting();
        }
        await editMusic(() => mine.delete(mix));
      }
    },
  );
  Widget selectionBar(List<Song> songs, {Mix? mix}) {
    final picked = songs.where((s) => selection.contains(s.url)).toList();
    final allSelected = songs.isNotEmpty && picked.length == songs.length;
    final remove = picked.isNotEmpty && picked.every(isLiked);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          onPressed: () {
            if (allSelected) {
              selection.clear();
            } else {
              selection.addAll(songs.map((s) => s.url));
            }
            update();
          },
          child: Text(allSelected ? '取消全选' : '全选'),
        ),
        text('${picked.length} 首', 13),
        button(
          Icons.queue_play_next_rounded,
          '下一首播放',
          picked.any((s) => s.url != p.song?.url)
              ? () => enqueue(picked, true)
              : null,
        ),
        button(
          Icons.queue_music_rounded,
          '添加到队列末尾',
          picked.any((s) => s.url != p.song?.url)
              ? () => enqueue(picked, false)
              : null,
        ),
        button(
          remove ? Icons.heart_broken_outlined : Icons.favorite_border_rounded,
          remove ? '批量取消收藏' : '批量收藏',
          picked.isEmpty
              ? null
              : () async {
                  var n = 0;
                  if (!await editMusic(
                    () => n = mine.setLiked(picked, !remove),
                    remove ? [] : picked,
                  )) {
                    return;
                  }
                  stopSelecting();
                  update();
                  message(
                    remove ? '已取消收藏 $n 首' : (n == 0 ? '歌曲已收藏' : '已收藏 $n 首'),
                  );
                },
        ),
        button(
          Icons.playlist_add_rounded,
          '添加到歌单',
          picked.isEmpty ? null : () => addToMix(picked),
        ),
        if (mix != null)
          button(
            Icons.playlist_remove_rounded,
            '从歌单移除',
            picked.isEmpty
                ? null
                : () async {
                    var n = 0;
                    if (!await editMusic(
                      () => n = mine.removeMany(mix, picked.map((s) => s.url)),
                    )) {
                      return;
                    }
                    stopSelecting();
                    update();
                    if (n > 0) message('已从歌单移除 $n 首');
                  },
          ),
        button(Icons.close_rounded, '结束选择', () {
          stopSelecting();
          update();
        }),
      ],
    );
  }

  Widget mixArt(Mix m, double size) {
    final preview = mine.tracks(m.urls.take(4));
    if (preview.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: c.primary.withValues(alpha: .11),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Icon(Icons.queue_music_rounded, color: c.primary),
      );
    }
    if (preview.length < 4) return art(preview.first, size);
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < 4; i += 2)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                art(preview[i], size / 2),
                art(preview[i + 1], size / 2),
              ],
            ),
        ],
      ),
    );
  }

  Widget playlists() {
    return ListView(
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 8,
          ),
          leading: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: const Color(0xffec6275).withValues(alpha: .12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.favorite_rounded, color: Color(0xffec6275)),
          ),
          title: text('我喜欢的音乐', 16, true),
          subtitle: text(
            '${mine.favorites.length} 首',
            13,
            false,
            c.onSurfaceVariant,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            likedOpen = true;
            update();
          },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: text('我的歌单', 18, true)),
            button(Icons.add, '新建歌单', () async {
              final name = await mixName();
              if (name != null && mounted) {
                await editMusic(() => mine.create(name));
              }
            }),
          ],
        ),
        if (mine.mixes.isEmpty)
          Center(child: text('暂无歌单', 15, false, c.outline)),
        for (final mix in mine.mixes)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 6,
              vertical: 5,
            ),
            leading: mixArt(mix, 52),
            title: text(mix.name, 16, true),
            subtitle: text(
              '${mix.urls.length} 首',
              13,
              false,
              c.onSurfaceVariant,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (mix.urls.isNotEmpty)
                  button(Icons.play_arrow_rounded, '播放歌单', () => playMix(mix)),
                mixMenu(mix),
              ],
            ),
            onTap: () {
              opened = mix;
              update();
            },
          ),
      ],
    );
  }

  Widget myPage() {
    if (opened case final mix?) {
      return trackList(mine.tracks(mix.urls), mix: mix, empty: '暂无歌曲');
    }
    if (likedOpen) return trackList(mine.liked, empty: '还没有收藏歌曲');
    return playlists();
  }
}

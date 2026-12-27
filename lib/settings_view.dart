part of 'main.dart';

extension SettingsView on HomeState {
  Future<(String, SourceClient)?> connection({
    MusicSource? source,
    Dav? storage,
    bool cloud = false,
  }) async {
    final old = source?.connection ?? storage;
    var type = old?.type ?? SourceType.webdav;
    var name = source?.name ?? '';
    var address = old?.root.toString() ?? '';
    if (cloud && address.endsWith('koolplay-lib/')) {
      address = address.substring(0, address.length - 'koolplay-lib/'.length);
    }
    var username = old?.user ?? '', secret = old?.password ?? '';
    String? hint;
    bool testing = false;
    bool enteredPassword = false;
    return showDialog<(String, SourceClient)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          Future<void> submit(bool test) async {
            refresh(() {
              testing = true;
              hint = null;
            });
            try {
              final d = type.connect(address.trim(), username.trim(), secret);
              if (old != null &&
                  secret.isNotEmpty &&
                  !enteredPassword &&
                  old.root.origin != d.root.origin) {
                d.client.close();
                refresh(() {
                  hint = '服务器已变化，请重新输入密码';
                });
                return;
              }
              if (test) {
                try {
                  await d.list(d.root.toString());
                } finally {
                  d.client.close();
                }
                if (ctx.mounted) {
                  refresh(() {
                    hint = '连接成功';
                  });
                }
              } else {
                final target = cloud
                    ? Dav(
                        d.root.resolve('koolplay-lib/').toString(),
                        d.user,
                        d.password,
                      )
                    : d;
                if (cloud) d.client.close();
                Navigator.pop(ctx, (
                  name.trim().isEmpty ? d.root.host : name.trim(),
                  target,
                ));
              }
            } catch (_) {
              if (ctx.mounted) {
                refresh(() {
                  hint = '请检查地址、账号和密码';
                });
              }
            } finally {
              if (ctx.mounted) {
                refresh(() {
                  testing = false;
                });
              }
            }
          }

          return AlertDialog(
            title: Text(
              cloud
                  ? 'WebDAV 存储'
                  : source == null
                  ? '添加音乐源'
                  : '编辑音乐源',
            ),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!cloud && source == null)
                      DropdownButtonFormField<SourceType>(
                        initialValue: type,
                        decoration: const InputDecoration(labelText: '类型'),
                        items: [
                          for (final t in SourceType.values)
                            DropdownMenuItem(value: t, child: Text(t.label)),
                        ],
                        onChanged: testing
                            ? null
                            : (t) => refresh(() {
                                type = t!;
                                hint = null;
                              }),
                      ),
                    if (!cloud)
                      TextFormField(
                        initialValue: name,
                        decoration: const InputDecoration(labelText: '名称'),
                        onChanged: (s) => name = s,
                      ),
                    TextFormField(
                      initialValue: address,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: type == SourceType.webdav
                            ? '服务器目录地址'
                            : '服务器地址',
                      ),
                      onChanged: (s) => address = s,
                    ),
                    TextFormField(
                      initialValue: username,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: '用户名'),
                      onChanged: (s) => username = s,
                    ),
                    TextFormField(
                      initialValue: secret,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: '密码'),
                      onChanged: (s) {
                        enteredPassword = true;
                        secret = s;
                      },
                    ),
                    if (hint != null) Text(hint!),
                    if (testing) const LinearProgressIndicator(),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: testing ? null : () => submit(true),
                child: const Text('测试连接'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: testing ? null : () => submit(false),
                child: Text(cloud ? '下一步' : '保存'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> changeStorage(bool cloud) async {
    Dav? server;
    if (cloud) {
      Dav? old;
      try {
        old = await p.serverFor(await p.db.read('lastCloud'));
      } catch (_) {
        /* 凭据不可用时仍允许重新配置 */
      }

      if (!mounted) return;
      final result = await connection(cloud: true, storage: old);
      old?.client.close();
      if (result == null || !mounted) return;
      server = result.$2 as Dav;
    }
    final dest = cloud ? 'WebDAV' : '本地';
    final same = server?.id == p.vault?.id;
    final merge = same || p.vault == null
        ? false
        : await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('切换到$dest存储'),
              content: Text('是否将当前音乐库同步到$dest？'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('直接切换'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('同步并切换'),
                ),
              ],
            ),
          );
    if (merge == null || !mounted) {
      server?.client.close();
      return;
    }
    await p.flush();
    if (await p.perform(() => p.switchVault(server, merge)) && mounted) {
      crumbs.clear();
      items = [];
      search.clear();
      opened = null;
      likedOpen = false;
      update();
    }
  }

  Future<void> editSource([MusicSource? old]) async {
    final result = await connection(source: old);
    if (result == null || !mounted) return;
    final next = MusicSource(result.$1, result.$2);
    if (next.id != old?.id && p.vault!.sources.containsKey(next.id)) {
      message('音乐源已存在');
      next.connection.client.close();
      return;
    }
    await p.perform(() => p.setSource(old, next));
  }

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
    library.clearCache();
    update();
  }

  List<Widget> cacheSettings() => [
    text('缓存', 18, true),
    Row(
      children: [
        const Expanded(child: Text('缓存上限')),
        DropdownButton<int>(
          value: p.lib!.limit ~/ 1073741824,
          items: [
            for (final gb in [1, 2, 5, 10, 20, 50])
              DropdownMenuItem(value: gb, child: Text('$gb GB')),
          ],
          onChanged: (v) {
            if (v == null) return;
            p.lib!.setLimit(v * 1073741824);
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
              p.lib?.files.keys.any((url) => url != p.lib?.current) == true
              ? clearCache
              : null,
          child: const Text('清空缓存'),
        ),
      ],
    ),
  ];
  Widget settings() => ListView(
    children: [
      text('存储模式', 18, true),
      ListTile(
        title: const Text('本地'),
        leading: const Icon(Icons.phone_iphone),
        trailing: !p.cloud && p.vault != null
            ? Icon(Icons.check, color: c.primary)
            : null,
        onTap: p.working || (!p.cloud && p.vault != null)
            ? null
            : () => changeStorage(false),
      ),
      ListTile(
        title: const Text('WebDAV'),
        leading: const Icon(Icons.cloud_outlined),
        trailing: p.cloud ? Icon(Icons.check, color: c.primary) : null,
        subtitle: p.cloud ? text(p.vault!.cloud!.root.host, 13) : null,
        onTap: p.working ? null : () => changeStorage(true),
      ),
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(child: text('音乐源', 18, true)),
          button(
            Icons.add,
            '添加音乐源',
            p.working || p.vault == null ? null : () => editSource(),
          ),
        ],
      ),
      for (final src in p.vault?.sources.values ?? <MusicSource>[])
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: text(src.name),
          subtitle: text(
            src.remote
                ? '${src.connection.type.label} · ${src.connection.root.host}'
                : 'WebDAV · ${src.connection.root.host} · ${src.index.length} 首',
            13,
          ),
          onTap: p.working ? null : () => editSource(src),
          trailing: PopupMenuButton<String>(
            enabled: !p.working,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
              if (!src.remote)
                const PopupMenuItem(value: 'scan', child: Text('刷新索引')),
              const PopupMenuItem(value: 'delete', child: Text('删除音乐源')),
            ],
            onSelected: (action) async {
              if (action == 'edit') await editSource(src);
              if (action == 'scan') await p.perform(() => p.scan(src));
              if (action == 'delete' &&
                  await confirm('删除音乐源「${src.name}」？', '删除') &&
                  mounted) {
                await p.perform(() => p.setSource(src, null));
              }
            },
          ),
        ),
      if (p.cloud) ...cacheSettings(),
    ],
  );
}

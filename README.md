# KoolPlay

Flutter WebDAV 音乐播放器。Android、iOS、Windows、macOS 共用音乐库、播放队列和缓存。当前在 Windows x64 验证。

## 使用

在设置里填写 WebDAV 目录地址、账号和密码，选择「测试并保存」。首版支持一个服务器，使用 Basic 认证。建议使用 HTTPS 和最终目录地址，客户端不会把凭据转发到重定向地址。服务器需支持 PROPFIND 和 GET，支持 Range 时可直接跳到尚未下载的位置。

播放时自动缓存。在「设置」中调整缓存上限、查看占用或清空缓存。音乐库连接失败时，「音乐」自动显示已完整缓存的歌曲，点击刷新可重新连接。默认上限 5 GB，按最近使用时间淘汰，当前歌曲暂时保留。更换账号后缓存按服务器和用户名隔离，切回原账号可再访问。可在换账号前清空缓存。

空格切换播放，Ctrl + 左右方向键切歌，Esc 收起队列或播放页。点击底栏封面打开完整播放器。

歌曲菜单和批量操作支持「下一首播放」和「添加到队列末尾」。队列中已有的歌曲会移到指定位置。队列支持拖动排序、移除、定位当前歌曲和清空。随机模式按洗牌后的顺序播放，退出随机模式会恢复常规顺序。

播放时等当前歌曲完整缓存后，空间允许时自动预加载下一首，使用同一缓存上限。单曲循环时暂停预加载。歌单内可按歌名、歌手、专辑或时长升序排列，也可以反转顺序。排序会保存到歌单，当前队列保持原有顺序。

## 沉浸式歌词

将同名歌词放在 WebDAV 音频文件旁边，例如 `Drift.mp3` 与 `Drift.lrc`。支持 UTF-8、带 BOM 的 UTF-16、普通 LRC、尖括号逐词 LRC、同一时间的双语行、重复时间标签及 offset 偏移。也可使用同名 .txt 或音频内嵌歌词。内嵌歌词在文件完整缓存后读取。歌词随歌曲缓存，删除歌曲缓存时一并移除。

点击播放栏封面进入沉浸式页面。点击有时间戳的行可跳转，手动滚动后 4 秒恢复跟随，右上角可切换封面和歌词。纯文本仅供手动浏览。不会向第三方歌词站点发送歌曲信息。

## Windows 开发

使用 Flutter 3.50.4、Visual Studio C++ 桌面开发工具、Rust MSVC 和 Windows SDK。在本机可临时设置 PowerShell 路径。

```powershell
$env:Path = "D:\sdk\flutter\bin;" + $env:Path
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build windows --release --no-pub
```

如果 Flutter 因符号链接权限报错，可启用开发者模式，或在工程目录执行下列命令，为当前插件创建本地目录联接后再次运行 flutter pub get。执行 flutter clean 或依赖变化后可能需要重新创建。

```powershell
$dir = "windows/flutter/ephemeral/.plugin_symlinks"
New-Item -ItemType Directory -Force $dir | Out-Null
foreach ($plugin in (Get-Content .flutter-plugins-dependencies -Raw | ConvertFrom-Json).plugins.windows) {
  $link = Join-Path $dir $plugin.name
  if (!(Test-Path -LiteralPath $link)) {
    New-Item -ItemType Junction -Path $link -Target ($plugin.path.Replace('\\','\')) | Out-Null
  }
}
flutter pub get
```

发布时复制整个 build/windows/x64/runner/Release 目录，保留 data 和所有 DLL。SMTC 插件生成代码依赖 flutter_rust_bridge 2.11.1，升级需一并核对。

## 移动端与 macOS

iOS 和 macOS 在 Mac 使用 Xcode 构建，Android 使用 Android SDK。Android 播放服务和通知已声明，远程连接使用 HTTPS，本地代理仅监听回环地址。

iOS 需要为 Runner 和 KoolPlayWidget 配置同一开发团队及 App Group，默认 group.com.kentxxq.koolplay。申请 CarPlay Audio 权限并选择包含该权限的签名描述文件。主屏幕小组件在 iOS 17 及以上支持直接播放控制。在设备上验证冷启动、后台音频中断、车机目录及离线播放。修改 Bundle ID 时同步修改 App Group 和共享 Swift 常量。

macOS 已配置本地代理入站、网络出站和钥匙串权限。需在签名的 Release 应用上验证权限和系统媒体按键。


## 变更日志

### v0.0.2 (2026-12-26)

补丁版本，应用内部版本为 0.0.2+2。功能与 v0.01 一致，仅更新版本号与发布说明。安装说明见 [GitHub Release](https://github.com/kentxxq/koolplay/releases/tag/v0.0.2)。

### v0.01 (2026-12-26)

首次发布 Windows、Android、macOS 和 iOS 构建包。支持 WebDAV 播放、自动缓存、歌词、收藏、歌单、播放历史、队列编辑和下一首预加载。应用内部版本为 0.0.1+1。安装说明见 [GitHub Release](https://github.com/kentxxq/koolplay/releases/tag/v0.01)。

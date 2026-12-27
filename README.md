# KoolPlay

KoolPlay 是 Flutter 个人音乐播放器，支持 Android、iOS、Windows 和 macOS。

开发入口见 [AGENTS.md](AGENTS.md)。业务和存储规则见[系统架构](docs/architecture.md)，界面约定见[视觉规范](docs/DESIGN.md)。

## 下载与安装

从 [GitHub Releases](https://github.com/kentxxq/koolplay/releases) 下载对应平台的安装包。Windows x64 仅提供 MSI，macOS 提供 DMG，Android 提供已签名 APK，iOS 提供未签名 IPA。安装步骤和签名状态见[发布说明](RELEASE.md)。

## 使用

默认使用本地模式，应用在应用支持目录下创建 `koolplay-lib`。在「设置 → 音乐源」可添加 WebDAV、Emby、Jellyfin 或 OpenSubsonic 音乐源。WebDAV 支持 Basic 认证。建议使用 HTTPS 和最终目录地址。WebDAV 音乐源需支持 PROPFIND 和 GET，支持 Range 时可以拖动试听进度。

「搜索」可逐层浏览目录或跨源查找文件名和已知的歌曲标签。添加 WebDAV 音乐源后自动建立索引，目录变化后可在音乐源菜单中刷新。试听不保存音频。收藏或加入歌单后会复制歌曲及相关歌词和封面到当前库。同一来源的歌曲只保存一份，移除最后一处引用后自动清理副本，原始文件始终保留。

Emby、Jellyfin 和 OpenSubsonic 填写服务器基础地址（含反向代理子路径）、用户名和密码。不要填写网页播放器地址或 OpenSubsonic 的 /rest 路径。三者通过服务器分页浏览和搜索，每页最多 100 首。收藏和加入歌单需要原文件下载权限。

「设置 → 存储模式」可以指定独立的 WebDAV 存储目录。程序在其下创建 `koolplay-lib`，要求支持 MKCOL、PUT、DELETE、强 ETag 和条件写入。切换时选择直接打开目标库，或先合并收藏、歌单、歌曲和音乐源。合并按来源和路径去重，保留目标歌单顺序，追加新歌曲。密码保存在设备安全存储中，换设备需重新填写。云端版本冲突时重新打开库再操作。

只有云端库支持播放缓存，可在设置调整上限、查看占用或清空。默认上限 5 GB，按最近使用时间淘汰，保留正在播放的歌曲。离线时可使用上次打开的云端库清单和已缓存歌曲。

在音乐页按空格切换播放，Ctrl + 左右方向键切歌，Esc 收起队列或播放页。点击底栏封面打开完整播放器。

歌曲菜单和批量操作支持「下一首播放」和「添加到队列末尾」。队列中已有的歌曲会移到指定位置。队列支持拖动排序、移除、定位当前歌曲和清空。随机模式按洗牌后的顺序播放，退出随机模式会恢复常规顺序。

云端库播放时等当前歌曲完整缓存后，空间允许时自动预加载下一首，使用同一缓存上限。单曲循环时暂停预加载。歌单内可按歌名、歌手、专辑或时长升序排列，也可以反转顺序。排序会保存到歌单，当前队列保持原有顺序。

## 沉浸式歌词

将同名歌词放在 WebDAV 音频文件旁边，例如 `Drift.mp3` 与 `Drift.lrc`。支持 UTF-8、带 BOM 的 UTF-16、普通 LRC、尖括号逐词 LRC、同一时间的双语行、重复时间标签及 offset 偏移。也可使用同名 .txt 或音频内嵌歌词。入库时读取内嵌歌词。云端清空缓存不会删除库中的歌词。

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

在仓库根目录用 WiX 5.0.2 将完整的 Release 目录打入单个 MSI。只需在构建机安装 WiX。使用 PowerShell 执行以下命令。

```powershell
dotnet tool install --global wix --version 5.0.2
$version = ((Select-String '^version: (\d+\.\d+\.\d+)' pubspec.yaml).Matches[0].Groups[1].Value)
$dir = (Resolve-Path build/windows/x64/runner/Release).Path
wix build windows/installer.wxs -arch x64 -wx -d "Version=$version" -d "ReleaseDir=$dir" -pdbtype none -o "dist/KoolPlay-v$version-windows-x64.msi"
```

升级时保持 [WiX 配置](windows/installer.wxs) 中的 UpgradeCode 不变，递增应用的三段版本号。SMTC 插件生成代码依赖 flutter_rust_bridge 2.11.1，升级需一并核对。

## 移动端与 macOS

iOS 和 macOS 在 Mac 使用 Xcode 构建，Android 使用 Android SDK。Android 播放服务和通知已声明，远程连接使用 HTTPS，本地代理仅监听回环地址。

iOS 需要为 Runner 和 KoolPlayWidget 配置同一开发团队及 App Group，默认 group.com.kentxxq.koolplay。申请 CarPlay Audio 权限并选择包含该权限的签名描述文件。主屏幕小组件在 iOS 17 及以上支持直接播放控制。在设备上验证冷启动、后台音频中断、车机目录及离线播放。修改 Bundle ID 时同步修改 App Group 和共享 Swift 常量。

macOS 已配置本地代理入站、网络出站和钥匙串权限。需在签名的 Release 应用上验证权限和系统媒体按键。[发布工作流](.github/workflows/release.yml) 使用系统自带的 hdiutil 创建压缩只读 DMG，校验并挂载检查应用和 Applications 链接。


## 变更日志

### v0.2.1 (2026-12-27)

修复 Windows 分段播放时临时文件被占用导致离线缓存失败的问题。 应用内部版本为 0.2.1+5。

### v0.2.0 (2026-12-27，构建未发布)

新增 Emby、Jellyfin 和 OpenSubsonic 音乐源，支持分页浏览、跨源搜索和试听。拥有原文件下载权限时，可收藏歌曲或加入歌单。应用内部版本为 0.2.0+4。

### v0.1.0 (2026-12-26)

新增多个只读 WebDAV 音乐源、本地与云端音乐库、跨源搜索与收藏歌单副本管理。Windows 改为 WiX MSI 安装包，macOS 改为 DMG 安装包。应用内部版本为 0.1.0+3。安装说明见 [GitHub Release](https://github.com/kentxxq/koolplay/releases/tag/v0.1.0)。

### v0.0.2 (2026-12-26)

补丁版本，应用内部版本为 0.0.2+2。功能与 v0.01 一致，仅更新版本号与发布说明。安装说明见 [GitHub Release](https://github.com/kentxxq/koolplay/releases/tag/v0.0.2)。

### v0.01 (2026-12-26)

首次发布 Windows、Android、macOS 和 iOS 构建包。支持 WebDAV 播放、自动缓存、歌词、收藏、歌单、播放历史、队列编辑和下一首预加载。应用内部版本为 0.0.1+1。安装说明见 [GitHub Release](https://github.com/kentxxq/koolplay/releases/tag/v0.01)。

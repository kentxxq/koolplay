# KoolPlay

KoolPlay 是支持多个只读 WebDAV 音乐源的 Flutter 个人音乐播放器。项目处于 PoC 阶段，只维护当前数据格式，不增加旧库迁移或双写逻辑。

## 项目文档

- 修改功能、存储、播放或跨端接口前，读[系统架构](docs/architecture.md)。
- 修改布局、主题和交互前，读[视觉与交互规范](docs/DESIGN.md)。
- 配置开发环境和打包参考 [README](README.md)，发布配置见 [release.yml](.github/workflows/release.yml)。

## 主要技术栈

使用 Flutter 3.50.4、Dart、Riverpod、Material UI、media_kit、Dio、Drift 和 flutter_secure_storage。依赖与版本约束以 [pubspec.yaml](pubspec.yaml) 和锁文件为准。

## 仓库结构

- `lib/` 包含共享界面、音乐库、媒体读取与播放控制。
- `test/` 包含业务测试、回环 WebDAV 服务和 Flutter Widget 测试。
- `android/`、`ios/`、`macos/`、`windows/` 负责系统集成、权限和构建。
- `.github/workflows/` 维护跨平台发布工作流。修改打包方式时同步检查 [Windows 安装配置](windows/installer.wxs)、[发布说明](RELEASE.md) 和发布文件清单。

## 常用命令

在仓库根目录执行，先将 Flutter SDK 的 bin 目录加入 PATH。

```sh
flutter pub get
dart format lib test
flutter analyze --no-pub
flutter test --no-pub
flutter build windows --release --no-pub
```

修改视觉规范时先运行 `vpx -p @google/design.md designmd spec --rules`，完成后运行 `vpx -p @google/design.md designmd lint docs/DESIGN.md`。

## 环境变量与密钥

本地启动无需预置音乐源凭据。通过应用设置配置连接。测试用回环服务和虚构凭据，禁止在代码、日志或文档中写真实地址、用户名、密码或签名密钥。

## 开发约定

- 中文沟通与注释，优先最小实现。临时脚本和中间数据放在已忽略的 `debug/` 下，使用 `tmpfile-AI-` 前缀。测试结束关闭进程、服务和数据库。
- Python 使用 `uv run`，Node 工具使用 `vp` 或 `vpx`，需要选择包管理器时选 pnpm。
- 在解析外部目录、清单和媒体文件时校验输入。网络错误、冲突和损坏数据不得当作空库保存。
- 业务修改补对应回归测试。涉及原生媒体控制、后台播放或签名权限时，单独记录已验证的平台和未验证场景。

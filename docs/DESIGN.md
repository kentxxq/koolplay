---
version: alpha
name: KoolPlay
description: 以歌曲与封面为主的跨平台音乐播放器
colors:
  primary: "#087D68"
  primary-dark: "#70E0BE"
  surface: "#FBFCFC"
  surface-dark: "#171B1C"
  favorite: "#EC6275"
typography:
  title:
    fontFamily: "system-ui"
    fontSize: 26px
    fontWeight: 600
  track:
    fontFamily: "system-ui"
    fontSize: 14px
    fontWeight: 600
spacing:
  page: 18px
  page-wide: 36px
rounded:
  field: 14px
  player: 20px
components:
  page:
    backgroundColor: "{colors.surface}"
    padding: "{spacing.page}"
    typography: "{typography.title}"
  wide-page:
    padding: "{spacing.page-wide}"
  current-track:
    textColor: "{colors.primary}"
    typography: "{typography.track}"
  current-track-dark:
    backgroundColor: "{colors.surface-dark}"
    textColor: "{colors.primary-dark}"
  favorite-icon:
    textColor: "{colors.favorite}"
  search:
    rounded: "{rounded.field}"
  mini-player:
    rounded: "{rounded.player}"
---

# KoolPlay

## Overview

以封面和歌名建立列表层级，主要操作靠近歌曲。界面使用 Flutter Material 组件，主题以 [design](../lib/main.dart) 为准。下列尺寸对应 Flutter 逻辑像素。

## Colors

浅色与深色均从青绿色种子生成 ColorScheme，默认跟随系统。当前歌曲和选中项使用 primary，次要信息使用 onSurfaceVariant。粉红色心形仅表示喜欢，状态同时通过实心或轮廓区分。错误使用主题 error 色。

## Typography

Windows 使用 Microsoft YaHei UI，其余平台跟随系统。页面标题为 26，分组标题为 18，歌单标题为 16，歌曲名称为 14，辅助信息为 12 至 13。标题和歌名使用 600 字重。列表单行文字溢出时显示省略号。

## Layout

- 窄屏底部固定音乐、搜索、设置三个入口。导航内容高 64，Material 背景延伸到屏幕边缘，导航组件自身处理底部与横向安全区。正文、迷你播放器和弹层分别保护可交互内容。
- 安全区内宽度至少 820 且屏幕高度至少 500 时使用宽屏布局，左栏宽 198。正文水平留白从 18 增至 36。宽屏窗口宽度达到 990 时队列在右侧占 310，其余情况使用底部面板。
- 迷你播放器紧邻导航。输入搜索词时为键盘和结果让出空间，可用高度不足 450 时收起底部导航。全屏播放器隐藏常规导航。

## Elevation & Depth

页面以 surface 为底，使用 surfaceContainer 系列区分侧栏、输入框和播放器。浮层队列通过遮罩隔开背景，点击遮罩关闭。歌曲行通过浅色背景标记正在播放的条目。

## Shapes

搜索和表单使用无描边填充输入框。窄屏迷你播放器使用 20 圆角。封面保持正方形，按尺寸调整圆角，缺图或读取失败时使用渐变底和均衡器图标。

## Motion & Micro-interaction

全屏播放器随封面色调在 500 毫秒内过渡，封面切换用 340 毫秒。歌词高亮和滚动跟随播放位置，用户手动浏览后等待 4 秒恢复跟随。点击有时间戳的歌词可定位播放。

## Voice & Content Strategy

使用简短中文动作词。空状态直接说明缺少的内容，提供可执行入口。操作失败显示原因或重试方向，不能把连接失败展示成空目录。

## Components

- 音乐首页固定展示「我喜欢的音乐」，下方列出歌单和新建入口。歌曲行支持更多菜单、批量选择和队列操作。
- 搜索框为空时展示来源与目录，有输入时展示跨源结果和来源名称。
- 设置先显示存储模式，再显示音乐源。仅云端库展示缓存管理。切换存储时将取消、直接切换和同步并切换区分为三个操作。
- 长操作显示线性进度和已完成数量，冲突操作禁用或提示等待。图标按钮提供中文提示。

## Do's and Don'ts

使用系统安全区和可用空间判断布局。避免按机型写死底部偏移，避免在导航外层再次添加底部安全区。不要仅用颜色区分收藏和选择状态。

# 墨读RSS（modu）

[![CI](https://img.shields.io/github/actions/workflow/status/bigshans/modu/ci.yml?branch=master&label=CI&cacheSeconds=300)](https://github.com/bigshans/modu/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/bigshans/modu?display_name=tag&cacheSeconds=300)](https://github.com/bigshans/modu/releases/latest)
[![Stars](https://img.shields.io/github/stars/bigshans/modu?cacheSeconds=300)](https://github.com/bigshans/modu/stargazers)
[![Platform](https://img.shields.io/badge/platform-Linux%20%7C%20Windows%20%7C%20Android-blue)](#下载与运行)

Linux / Windows 桌面 + Android 的 RSS 阅读器，Flutter 单套界面。**把正文干净地抓下来，整篇翻译，读得舒服。**

- **正文提取**：按 Defuddle 流水线去广告、去导航、保留代码 / 公式 / 图片，缓存到 SQLite 离线可读；feed 只有摘要时自动抓原网页
- **整篇翻译**：原文 / 译文 / 双语对照逐段对照，支持 Google（免 key）与 OpenAI 兼容 LLM
- **AI 日报**：每天把订阅压成一份日报，可继续追问、按需检索当天文章
- **内嵌阅读**：去广告网页阅读、网页与视频全屏（Linux / Windows / Android）
- **订阅管理**：文件夹文件树、按订阅设更新频率、OPML 导入导出、RSSHub 自动识别路由
- **局域网同步**：扫码传订阅、正文、已读与收藏，两边各自挑要收下的内容
- **桌面体验**：响应式三栏 / 两栏、常驻托盘、单实例、快捷键；Android 由 WorkManager 后台更新并通知

## 界面实拍

以下均为本机真实运行截图（Linux 桌面版 + Android 版）。

| 三栏阅读 · 正文提取 | AI 摘要 |
| --- | --- |
| ![三栏阅读](docs/images/reader.png) | ![AI 摘要](docs/images/summary.png) |

| 深色模式 | 局域网同步（桌面 + 手机） |
| --- | --- |
| ![深色模式](docs/images/dark.png) | ![局域网同步](docs/images/lan-sync.png) ![手机局域网同步](docs/images/lan-phone.png) |

## 下载与运行

直接到 [Releases](https://github.com/bigshans/modu/releases/latest) 拿对应平台的安装包：

每个版本（[全部 Releases](https://github.com/bigshans/modu/releases)）都附有各平台安装包：

| 平台 | 产物 |
| --- | --- |
| Arch Linux | `modu-<版本>-1-x86_64.pkg.tar.zst` |
| Linux 通用 | `modu-<版本>-linux-x64.AppImage` / `.deb` / `.rpm` / `.tar.gz` |
| Windows | `modu-<版本>-windows-x64-setup.exe`（安装版）/ `modu-<版本>-windows-x64.zip`（免安装） |
| Android | `modu-<版本>-arm64-v8a.apk` / `armeabi-v7a.apk` / `x86_64.apk` / `universal.apk` |
| 从源码跑 | `flutter pub get && flutter run -d linux` |

## 功能与构建详解

实现细节、构建脚本参数、Android 签名、RSSHub / 局域网同步 / 翻译引擎 / 数据存储等完整说明，见 [docs/FEATURES.md](docs/FEATURES.md)。

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=bigshans/modu&type=Date)](https://star-history.com/#bigshans/modu&Date)

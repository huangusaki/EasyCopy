<div align="center">

<img src="../assets/icons/app_icon_rounded_1024.png" alt="EasyCopy" width="120" />

# EasyCopy

<p>
  <a href="https://github.com/huangusaki/EasyCopy/releases/latest"><img src="https://img.shields.io/github/v/release/huangusaki/EasyCopy?style=flat-square&label=release" alt="release" /></a>
  <img src="https://img.shields.io/badge/platform-Android%20%7C%20Windows%20%7C%20iOS%20(Beta)-blue?style=flat-square" alt="platform" />
  <a href="https://github.com/huangusaki/EasyCopy/releases"><img src="https://img.shields.io/github/downloads/huangusaki/EasyCopy/total?style=flat-square&label=downloads" alt="downloads" /></a>
</p>

</div>

---

基于 Flutter 与 Rust 开发的第三方漫画客户端，支持 **Android**、**Windows** 和 **iOS (Beta)**。界面和阅读交互由 Flutter 实现，静态网页解析、漫画归档与批量图片校验由 Rust 处理。

## 截图预览

### Android

<div align="center">

<table>
  <tr>
    <td align="center"><strong>发现筛选</strong></td>
    <td align="center"><strong>作品详情</strong></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/browse-discover-filters-light.jpg" width="260" /></td>
    <td align="center"><img src="screenshots/comic-detail-light.jpg" width="260" /></td>
  </tr>
  <tr>
    <td align="center"><strong>阅读页 & 评论</strong></td>
    <td align="center"><strong>阅读设置</strong></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/reader-page-comments-light.jpg" width="260" /></td>
    <td align="center"><img src="screenshots/reader-settings-light.jpg" width="260" /></td>
  </tr>
</table>

</div>

### 平板书本阅读

<div align="center">

<img src="screenshots/android-tablet-book-mode.png" alt="平板横屏书本阅读模式" width="820" />

</div>

### Windows

<div align="center">

<table>
  <tr>
    <td align="center"><strong>发现筛选</strong></td>
    <td align="center"><strong>设置</strong></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/windows-browse-discover-filters-dark.png" width="400" /></td>
    <td align="center"><img src="screenshots/windows-settings-dark.png" width="400" /></td>
  </tr>
</table>

</div>

## 功能特性

- **阅读**：条漫、单页与横屏双页书本三种阅读模式，支持双指缩放、可选的双击放大、音量键与定时翻页、自动记录并恢复阅读进度。
- **浏览**：分类筛选、排行榜、全局搜索、繁简转换、漫画与作者屏蔽，书架支持本地管理与更新提示。
- **缓存**：离线下载与断点续传、一键补选未缓存章节、ZIP / CBZ 本地导入导出，支持自定义及迁移缓存目录。
- **网络**：QUIC / TCP 自适应连接、系统与自定义代理（含 Windows PAC）、DoH、优选 IP 与断网离线模式；支持节点测速切换，以及原生和网页两种登录方式。
- **界面**：多套主题配色，支持深浅色跟随系统、Material You 动态取色和自定义壁纸，适配手机与平板布局。
- **桌面端**：Windows 端适配宽屏布局，支持右键卡片快速预览、键盘快捷键与全屏阅读。

## 下载安装

前往 [**Releases**](https://github.com/huangusaki/EasyCopy/releases/latest) 页面下载最新版本：

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| Android | `*-android-<abi>.apk` | 主流设备请下载 `arm64-v8a` 版本 |
| Windows | `*-windows-x64.zip` | 绿色版，解压后直接运行 exe |
| iOS (Beta) | `*-ios-arm64.ipa` | 未签名测试版，需自行签名后安装 |

> **注意**：Windows 端的网页登录依赖 **WebView2 Runtime**（Win11 已内置；未安装时不影响使用账号密码直接登录）。

## 编译构建

编译环境需安装 **Flutter 3.41.4** 与 **Rust stable（含 Cargo）**；构建 Android 另需 Java 17 与 Android NDK，构建 Windows 需安装 Visual Studio C++ 桌面开发工具。Flutter 构建或测试时会自动编译并加载 Rust 核心库。

- 本地测试支持 Windows x64、macOS 与 Linux（glibc，x64 / ARM64），也可用 `cargo test --manifest-path rust/Cargo.toml --locked --lib` 单独运行 Rust 测试。
- 仓库未直接提交 `ios/` 目录，如需在 macOS 上打包未签名 IPA，可参考 [ios-unsigned.yml](../.github/workflows/ios-unsigned.yml)。

```bash
# 构建 Android 时安装对应目标
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android

# 获取依赖
flutter pub get

# 调试运行
flutter run -d android
flutter run -d windows

# 构建发布包
flutter build apk --release --split-per-abi
flutter build windows --release
```

## 许可证与声明

本项目基于 [GPL-3.0](../LICENSE) 协议开源。第三方依赖及 OpenCC 字典的相关声明见 [NOTICE](../NOTICE)。

**免责声明**：本项目仅为第三方客户端，与任何漫画站点无关，不提供也不存储任何漫画内容。请支持正版。

---

<div align="center">
  <sub>Built by <a href="https://github.com/huangusaki">Huangusaki</a></sub>
</div>

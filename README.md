<p align="center">
  <img src="docs/assets/taka-readme-hero.jpg" width="1200" alt="Taka 折纸鹰品牌横幅">
</p>

# Taka

[![Release](https://img.shields.io/github/v/release/ppw-stack/taka?display_name=tag)](https://github.com/ppw-stack/taka/releases)
[![CI](https://github.com/ppw-stack/taka/actions/workflows/ci.yml/badge.svg)](https://github.com/ppw-stack/taka/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/platform-iOS%2017%2B%20%7C%20iPadOS%2017%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)
[![License](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)

**画质优先、零打扰的 iOS / iPadOS 本地与私有云漫画阅读器**

*Sharp, zero-distraction manga reader for your local & NAS library.*

- **产品形态**：本地 / NAS / 私有云与网盘专业漫画阅读器（完全免费、无内购、无广告、无账号体系、零云端 API 持续成本）
- **目标平台**：iOS 17.0+ / iPadOS 17.0+
- **核心技术栈**：Swift 5.9+ · SwiftUI + `@Observable` + SwiftData + ImageIO + Core ML + VisionKit + Network.framework

## 三套应用图标

| Ink · 墨黑经典（默认） | Paper · 和纸浅白 | Sapphire · 深海玻璃蓝 |
| :---: | :---: | :---: |
| <img src="MangaReader/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" alt="Taka Ink 墨黑经典图标"> | <img src="MangaReader/Resources/Assets.xcassets/AppIconPaper.appiconset/AppIconPaper.png" width="128" alt="Taka Paper 和纸浅白图标"> | <img src="MangaReader/Resources/Assets.xcassets/AppIconSapphire.appiconset/AppIconSapphire.png" width="128" alt="Taka Sapphire 深海玻璃蓝图标"> |

可在 **设置 → 应用图标** 中切换 Ink / Paper / Sapphire。

## 核心功能

- **本地书库与压缩包引擎**：文件头魔数嗅探、ZIP/CBZ Central Directory 随机访问、RAR/CBR（`Unrar.swift`，支持无损重打包 CBZ）、PDFKit、`ComicInfo.xml` 优先解析、自然排序与垃圾文件过滤、分类存储统计与一键清理临时缓存。
- **私有云与网盘直连**：支持 SMB（`AMSMB2`）、WebDAV（`PROPFIND` + `Range`）、Komga（OPDS / OPDS-PSE）、Kavita（`KavitaClient`）、iCloud Drive 与光鸭网盘（`GuangYaPanClient`）；内置局域网 Wi-Fi 网页传书（`NWListener`）、远程目录树浏览器与离网缓存降级浏览。
- **沉浸阅读器与 v1.2/v1.3 交互**：浅色主界面 + 深色 OLED 阅读器 HUD 互斥状态机；支持单页（RTL/LTR）、iPad 横屏跨页双页（封面偏移校正 + 宽图自动独占）、条漫瀑布流（`2048px` 安全切片防 Metal 纹理上限）、竖屏宽图自动拆页、拟真卷页动画（Page Curl）、手势优先级仲裁、RTL 反向进度条离轨精调与撤销锚点、阻尼拉动跨卷续读、自动去白边、四维动态预加载（`DynamicPreloadPolicy`），以及外接键盘与蓝牙手柄（`GCController`）映射（严格遵守 App Store Guideline 2.5.9）。
- **端侧 Core ML 超分画质增强**：内置 6 款 FP16 小瓦片生产预设（4 款黑白漫画 + 2 款彩色插画/条漫），支持黑白/彩色自动双路由、离线批量超分、保网点 `1×` / `2×` 超分与长按原图对比，提供国内镜像与 Hugging Face 官方源下载并展示各模型许可证。
- **元数据、进度追踪与隐私安全**：无 `ComicInfo.xml` 时支持多源元数据刮削（Bangumi / MangaDex / AniList）、Bangumi / AniList 阅读进度追踪（防倒退 + 无痕/隐私强隔离）、智能合集与纯本地阅读统计（含活跃热力图）、VisionKit Live Text 实况文本、Face ID 隐私书架、多任务后台防窥模糊，所有密码与 Token 均通过 Keychain 加密存储。

## 架构概览

```mermaid
flowchart TB
    UI["SwiftUI + @Observable<br/>书架 · 详情 · 阅读器 · 远程书库 · 设置"]
    Core["MangaReaderCore<br/>Models + Services"]
    UI --> Core
    Core --> Local["本地书库<br/>ZIP / CBZ · RAR / CBR · PDF"]
    Core --> Remote["NAS / 私有云 / 网盘<br/>SMB · WebDAV · Komga · Kavita<br/>iCloud Drive · 光鸭网盘"]
    Core --> Imaging["阅读与画质<br/>ImageIO · Core ML · VisionKit"]
    Core --> Storage["本地持久化与安全<br/>SwiftData · 文件系统 · Keychain"]
```

## 界面预览

以下截图由 [`scripts/capture-screenshots.sh`](scripts/capture-screenshots.sh) 在 iOS / iPadOS 模拟器中自动采集，仅使用项目原创示例素材（拍摄规范见 [docs/assets/README.md](docs/assets/README.md)）；拟真卷页与 AI 对比动效待真机录屏补充。

| iPhone 书架 | iPhone 沉浸阅读器 | iPhone 深色 HUD |
| :---: | :---: | :---: |
| <img src="docs/assets/iphone-bookshelf.png" width="220" alt="iPhone 书架"> | <img src="docs/assets/iphone-reader.jpg" width="220" alt="iPhone 沉浸阅读器"> | <img src="docs/assets/iphone-reader-hud.jpg" width="220" alt="iPhone 深色 HUD"> |

| iPad 书架 | iPad 横屏双页 | iPad 深色 HUD |
| :---: | :---: | :---: |
| <img src="docs/assets/ipad-bookshelf.png" width="380" alt="iPad 书架"> | <img src="docs/assets/ipad-reader.jpg" width="380" alt="iPad 横屏双页阅读"> | <img src="docs/assets/ipad-reader-hud.jpg" width="380" alt="iPad 深色 HUD"> |

设计原型见 [stitch/README.md](stitch/README.md)。

## 文档与原型

- 核心开发规格（v1.1）：[docs/spec.md](docs/spec.md)
- v1.2 增量规格（拆页 / 卷页 / 追踪 / 刮削 / 智能合集 / 统计）：[docs/spec_v1_2.md](docs/spec_v1_2.md)
- v1.3 交互优化规格（手势仲裁 / 离轨精调 / 跨卷衔接 / 感知速度）：[docs/spec_v1_3.md](docs/spec_v1_3.md)
- Stitch 定稿原型归档：[stitch/README.md](stitch/README.md)
- OTA 部署说明：[docs/ios-ota-deploy.md](docs/ios-ota-deploy.md)

## 本地构建与测试

### 1. 运行核心引擎单元测试（无需 Xcode）
```bash
swift test
```
涵盖魔数嗅探、ZIP/CBZ Central Directory 随机访问、`ComicInfo.xml` 解析、`ImageIO` 下采样与条漫 `2048px` 切片、四维动态预加载、存储清理、WebDAV `PROPFIND` / `Range`、OPDS-PSE / Kavita、Wi-Fi 传书 HTTP 服务实测、去白边、iPad 双页排版、端侧分块超分与离线批量超分、元数据刮削与追踪、智能合集、外设映射与光鸭网盘 / PKCE OAuth。

### 2. 生成 iOS / iPadOS Xcode 工程
在已安装 Xcode 的 macOS 上执行：
```bash
brew install xcodegen
xcodegen generate
open MangaReader.xcodeproj
```

### 3. 配置签名（Fork 后必读）

仓库不包含任何 Apple Developer Team ID。首次构建请在 Xcode 的 **Signing & Capabilities** 中选择你自己的 Team；命令行构建可通过构建设置传入，例如 `xcodebuild ... DEVELOPMENT_TEAM=你的TeamID`。

如不希望沿用 `com.ppwstack.mangareader` 这个 Bundle ID，请同步修改 `project.yml` 的 `options.bundleIdPrefix` / `PRODUCT_BUNDLE_IDENTIFIER`、`MangaReader/Resources/Info.plist` 中的 URL Scheme，以及 `scripts/build-unsigned-ipa.sh` 里的 `BUNDLE_ID`。注意：更换 Bundle ID 会被系统视为新 App，无法覆盖升级已有安装。

### 品牌命名与旧版兼容

Taka 是对外品牌名，GitHub 仓库使用 `ppw-stack/taka`。为保持工程引用与旧版数据兼容，Swift 包 `MangaReaderCore`、Xcode Target / Scheme `MangaReader`、默认 Bundle ID `com.ppwstack.mangareader` 及既有 `mangareader` URL Scheme 均保持不变。历史 `UserDefaults` / `Keychain` 标识也继续沿用，不随品牌更名迁移。

## 隐私与诊断日志

- App 默认不向任何服务器上传数据；"一键上报诊断日志"必须由用户显式填写上报地址与上传 Token 后才会触发。
- 日志在打包前会经过 `LogRedactor` 脱敏（隐藏密码、Token、Cookie 等），但设备型号、系统版本与滚动日志仍可能包含本地网络信息，分享前请自行确认。
- 仓库不包含任何真实服务器地址、域名或凭据，`.env.ota.example` 仅提供占位符模板。OTA 部署请参考 [docs/ios-ota-deploy.md](docs/ios-ota-deploy.md)。

## OTA 发布（仅维护者）

`.github/workflows/release-ios-ota.yml` 通过 `workflow_dispatch` 手动触发，构建未签名 IPA 并推送到 OTA 服务器。它依赖上游仓库 `deploy` environment 中的 6 个 Secrets（`SERVER_HOST` / `SERVER_PORT` / `SERVER_USER` / `SERVER_SSH_KEY` / `SERVER_TARGET_DIR` / `OTA_BASE_URL`）。

该 job 已加 `if: github.repository == 'ppw-stack/taka'`，**Fork 仓库中会直接跳过**，不会因缺少 Secrets 而失败。自行部署请参考 [docs/ios-ota-deploy.md](docs/ios-ota-deploy.md) 并配置自己的 Secrets。

## 研发里程碑与路线图

### 已完成
- [x] **Phase 1（MVP 本地闭环）**：浅色主界面 + 深色 HUD Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/CBR/PDF 导入 + `ComicInfo.xml` 解析 + 全屏阅读器（互斥状态机、RTL 滑块、ImageIO 防 OOM、条漫切片）+ 存储管理与一键清缓存
- [x] **Phase 2（私有云与隐私）**：SMB / WebDAV (`PROPFIND` + `Range`) / Komga (OPDS-PSE) / Kavita 接入 + 远程目录树浏览器 + Wi-Fi 网页传书 (`NWListener`) + Face ID 隐私书架 + 后台防窥模糊 + 自动去白边 + iPad 横屏双页排版
- [x] **Phase 3（画质增强、网盘与外设）**：6 款 Core ML 模型自动双路由与离线批量超分（保网点 `1×` / `2×` + 长按对比）+ VisionKit Live Text 实况文本 + 蓝牙手柄/键盘映射（遵守 Guideline 2.5.9）+ iCloud Drive 与光鸭网盘接入
- [x] **v1.2 / v1.3 体验与生态升级**：竖屏宽图自动拆页 + 拟真卷页动画 + 手势仲裁 / 离轨精调 / 跨卷阻尼续读 + 四维动态预加载 + Bangumi / AniList 进度追踪与多源元数据刮削 + 智能合集 + 纯本地阅读统计

### 路线图（待开发）
- [ ] **CloudKit 跨设备轻量进度同步**：仅同步页码、书签与收藏索引（不同步大体积漫画文件），当前版本仅使用本地持久化 SwiftData 容器
- [ ] **更多国内网盘适配**：阿里云盘、百度网盘（当前已支持 iCloud Drive 与光鸭网盘）
- [ ] **Apple Pencil Pro 手势交互（iPadOS 17.5+）**：双击/捏合手势绑定与 `ReaderSettings` 对应偏好键（含放大镜持久化开关）

## Developing

想参与贡献或在本地运行？请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。

```bash
swift test                       # 核心引擎单元测试（无需 Xcode）
xcodegen generate                # 生成 Xcode 工程
./scripts/capture-screenshots.sh # 重新生成 README 界面截图（需要 iOS 模拟器）
```

- 目录结构与分层见上文“架构概览”，规格文档见 [docs/](docs/)。
- 提交前请确认 `swift test` 通过、`git diff --check` 无报错，其余清单见贡献指南。

<a href="https://github.com/ppw-stack/taka/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=ppw-stack/taka&max=500&columns=30" alt="Taka contributors" />
</a>

## Star History

<a href="https://star-history.com/#ppw-stack/taka&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=ppw-stack/taka&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=ppw-stack/taka&type=Date" />
    <img alt="GitHub star history chart for ppw-stack/taka" src="https://api.star-history.com/svg?repos=ppw-stack/taka&type=Date" width="880" />
  </picture>
</a>

## 许可证

- 项目源代码采用 **Apache License 2.0**，见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
- 第三方依赖、UnRAR 许可以及 Core ML 模型权重授权见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- 注意：MangaJaNai（CC BY-NC 4.0）、IllustrationJaNai（CC BY-NC-SA 4.0）、Waifu2x（MIT）等模型权重**不适用** Apache-2.0，且前两者禁止商业使用，请勿直接商用。

## 贡献与安全

- 贡献流程与代码规范：[CONTRIBUTING.md](CONTRIBUTING.md)
- 社区行为准则：[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- 安全漏洞披露：[SECURITY.md](SECURITY.md)（请勿公开提交漏洞细节）

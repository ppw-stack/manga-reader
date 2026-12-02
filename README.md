# MangaReader (iOS / iPadOS)

面向本地收藏与 NAS / 私有云用户的画质优先、零打扰专业漫画阅读器。

- **产品形态**：本地 / NAS / 私有云与网盘专业漫画阅读器（首版完全免费、无内购、无广告、无账号体系、零云端 API 持续成本）
- **目标平台**：iOS 17.0+ / iPadOS 17.0+
- **核心技术栈**：SwiftUI + `@Observable` + SwiftData + ImageIO + Core ML + VisionKit + Network.framework

## 文档与原型

- 完整开发规格文档：[docs/spec.md](docs/spec.md)
- Stitch 定稿原型归档：[stitch/README.md](stitch/README.md)

## 本地构建与测试

### 1. 运行核心引擎单元测试（无需 Xcode）
```bash
swift test
```
涵盖魔数嗅探、ZIP/CBZ Central Directory 随机访问、`ComicInfo.xml` 解析、`ImageIO` 下采样与条漫 `2048px` 切片、存储清理、WebDAV `PROPFIND` / `Range`、OPDS-PSE、Wi-Fi 传书 HTTP 服务实测、去白边、iPad 双页排版、端侧 `512×512` 分块超分、外设映射与网盘 PKCE OAuth。

### 2. 生成 iOS / iPadOS Xcode 工程
在已安装 Xcode 的 macOS 上执行：
```bash
brew install xcodegen
xcodegen generate
open MangaReader.xcodeproj
```

## 研发里程碑状态

- [x] **Phase 1（MVP 本地闭环）**：Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/PDF 导入 + `ComicInfo.xml` 解析 + 全屏深色 HUD 阅读器（互斥状态机、RTL 滑块、ImageIO 防 OOM、条漫切片）+ 存储管理与一键清缓存
- [x] **Phase 2（私有云与同步）**：WebDAV (`PROPFIND` + `Range`) + Komga (OPDS-PSE) + 远程目录树浏览器 + Wi-Fi 网页传书 (`NWListener`) + Face ID 隐私书架 + 后台防窥模糊 + 自动去白边 + iPad 横屏双页排版
- [x] **Phase 3（画质增强与外设）**：端侧 Core ML `512×512` 分块超分去噪（保网点 `1×` / `2×` 超分 + 长按对比）+ VisionKit Live Text 实况文本 + 蓝牙手柄/键盘映射（遵守 Guideline 2.5.9）+ 国内网盘 OpenAPI OAuth2 PKCE

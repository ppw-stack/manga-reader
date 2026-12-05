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

### 3. 配置签名（Fork 后必读）

仓库不包含任何 Apple Developer Team ID。首次构建请在 Xcode 的 **Signing & Capabilities** 中选择你自己的 Team；命令行构建可通过构建设置传入，例如 `xcodebuild ... DEVELOPMENT_TEAM=你的TeamID`。

如不希望沿用 `com.ppwstack.mangareader` 这个 Bundle ID，请同步修改 `project.yml` 的 `PRODUCT_BUNDLE_IDENTIFIER`、`MangaReader/Resources/Info.plist` 中的 URL Scheme，以及 `scripts/build-unsigned-ipa.sh` 里的 `BUNDLE_ID`。注意：更换 Bundle ID 会被系统视为新 App，无法覆盖升级已有安装。

## 隐私与诊断日志

- App 默认不向任何服务器上传数据；"一键上报诊断日志"必须由用户显式填写上报地址与上传 Token 后才会触发。
- 日志在打包前会经过 `LogRedactor` 脱敏（隐藏密码、Token、Cookie 等），但设备型号、系统版本与滚动日志仍可能包含本地网络信息，分享前请自行确认。
- 仓库不包含任何真实服务器地址、域名或凭据，`.env.ota.example` 仅提供占位符模板。OTA 部署请参考 [docs/ios-ota-deploy.md](docs/ios-ota-deploy.md)。

## OTA 发布（仅维护者）

`.github/workflows/release-ios-ota.yml` 通过 `workflow_dispatch` 手动触发，构建未签名 IPA 并推送到 OTA 服务器。它依赖上游仓库 `deploy` environment 中的 6 个 Secrets（`SERVER_HOST` / `SERVER_PORT` / `SERVER_USER` / `SERVER_SSH_KEY` / `SERVER_TARGET_DIR` / `OTA_BASE_URL`）。

该 job 已加 `if: github.repository == 'ppw-stack/stitch-ios-manga-reader-library'`，**Fork 仓库中会直接跳过**，不会因缺少 Secrets 而失败。自行部署请参考 [docs/ios-ota-deploy.md](docs/ios-ota-deploy.md) 并配置自己的 Secrets。

## 研发里程碑状态

- [x] **Phase 1（MVP 本地闭环）**：Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/PDF 导入 + `ComicInfo.xml` 解析 + 全屏深色 HUD 阅读器（互斥状态机、RTL 滑块、ImageIO 防 OOM、条漫切片）+ 存储管理与一键清缓存
- [x] **Phase 2（私有云与同步）**：WebDAV (`PROPFIND` + `Range`) + Komga (OPDS-PSE) + 远程目录树浏览器 + Wi-Fi 网页传书 (`NWListener`) + Face ID 隐私书架 + 后台防窥模糊 + 自动去白边 + iPad 横屏双页排版
- [x] **Phase 3（画质增强与外设）**：端侧 Core ML `512×512` 分块超分去噪（保网点 `1×` / `2×` 超分 + 长按对比）+ VisionKit Live Text 实况文本 + 蓝牙手柄/键盘映射（遵守 Guideline 2.5.9）+ 国内网盘 OpenAPI OAuth2 PKCE

## 许可证

- 项目源代码采用 **Apache License 2.0**，见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
- 第三方依赖、UnRAR 许可以及 Core ML 模型权重授权见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- 注意：MangaJaNai（CC BY-NC 4.0）、IllustrationJaNai（CC BY-NC-SA 4.0）、Waifu2x（MIT）等模型权重**不适用** Apache-2.0，且前两者禁止商业使用，请勿直接商用。

## 贡献与安全

- 贡献流程与代码规范：[CONTRIBUTING.md](CONTRIBUTING.md)
- 社区行为准则：[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- 安全漏洞披露：[SECURITY.md](SECURITY.md)（请勿公开提交漏洞细节）

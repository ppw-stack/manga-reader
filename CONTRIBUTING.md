# 贡献指南

感谢你愿意为 MangaReader 做出贡献。本文说明如何报告问题、提交改动以及本地验证方式。

参与本项目即表示你同意遵守 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。

## 报告问题

- **普通 Bug / 功能建议**：使用 GitHub Issues，并尽量附上复现步骤、版本、iOS 版本与设备型号。
- **安全漏洞**：请勿公开披露，按 [SECURITY.md](SECURITY.md) 的流程私密报告。
- 提交前请先搜索已有 Issue，避免重复。

## 提交改动

1. **先沟通再动手**：较大的改动（新功能、架构调整、替换核心依赖、改变数据模型）请先开 Issue 说明方案，达成一致后再写代码，避免白做。
2. **保持聚焦**：一个 PR 只做一件事，避免把格式化、重构和功能混在一起。
3. **从 `main` 拉分支**：建议命名 `feat/...`、`fix/...`、`docs/...`。
4. **提交信息**：使用简洁的 Conventional Commits 风格，例如：
   - `feat(reader): add double-page spread for landscape`
   - `fix(remote): handle WebDAV 401 during refresh`
   - `docs: clarify OTA deployment placeholders`
5. **PR 描述**：说明动机、实现方式、验证步骤；如涉及 UI，请附截图或录屏。

## 本地构建与测试

环境要求：macOS + Xcode（支持 iOS 17 SDK），以及 `xcodegen`。

```bash
# 1. 核心引擎单元测试（无需 Xcode 工程）
swift test

# 2. 生成 Xcode 工程
brew install xcodegen
xcodegen generate
open MangaReader.xcodeproj
```

提交前请确认：

- `swift test` 全部通过
- `git diff --check` 无空白错误（`LICENSES/` 下的许可证原文除外）
- 新增逻辑有对应测试；修复 Bug 时尽量补回归测试
- 没有提交构建产物、模型权重、`.env.ota`、`dist-ota/` 或任何真实凭据

## 代码风格

- Swift 5.9+ / SwiftUI（与 `Package.swift` 的 `swift-tools-version: 5.9` 及 `project.yml` 的 `SWIFT_VERSION: "5.9"` 保持一致），尽量沿用现有目录结构与命名。
- 使用 `@Observable`、依赖注入与现有 Service 分层，不要绕过既有抽象直接访问底层。
- 新增第三方依赖前请先讨论：优先使用系统框架，避免引入体积大或许可证不兼容的库。
- 注释与文档使用中文，保持与现有代码一致；面向公众的 API 文档可中英混合。
- 不要提交格式化无关的大范围改动。

## 素材与模型

- 请勿提交来源不明或授权不清的漫画封面、扫描图、字体或模型权重。
- 新增模型或素材时，请同步更新 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，注明来源与许可证。
- 模型权重非商业授权，禁止随 PR 提交或用于商业分发。

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。你提交的贡献将按同一许可证授权，无需签署额外的 CLA。提交即表示你确认自己有权提供该代码，并同意以 Apache-2.0 分发。

## 维护者说明

- OTA 发布 workflow（`.github/workflows/release-ios-ota.yml`）依赖维护者仓库的 Secrets，仅能在上游仓库运行；Fork 后请自行配置或禁用。
- 重大版本发版或新增核心模块时，请同步检查并更新根目录 [README.md](README.md) 的功能清单与里程碑状态。
- 维护者可能对 PR 做 squash merge，并在合并时调整提交信息。

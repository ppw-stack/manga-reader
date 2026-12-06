# Repository Workflow & Engineering Rules (AGENTS.md)

本文件定义人类开发者与所有 AI Agent 在本仓库必须遵守的提交、分支与发版规范。

## 1. 分支与提交流程（强制）

- **禁止直接在 `main` 分支 `git commit` 或 `git push`**。本地由 `.githooks/` 拦截，远端由 GitHub Branch Protection 强制执行（含管理员）。
- 首次克隆或切换工作目录后，运行 `./scripts/setup-git-hooks.sh` 启用本地钩子。
- 所有改动必须从最新 `origin/main` 切出分支：
  - `feat/<short-name>`：新功能
  - `fix/<short-name>`：缺陷修复
  - `chore/<short-name>`：工程/配置/发版
  - `docs/<short-name>`：文档更新
- 提交信息遵循 Conventional Commits，例如：`feat(tracking): ...`、`fix(reader): ...`、`chore(release): ...`。
- 推送分支后通过 Pull Request 合并到 `main`，必须等待 CI（`MangaReaderCore Unit Tests`）通过后再合并（推荐 Squash Merge）。

## 2. 项目文件与测试

- 修改 `project.yml` 后必须运行 `xcodegen generate`，保证 `MangaReader.xcodeproj/project.pbxproj` 与 `MangaReader/Resources/Info.plist` 同步（CI 会严格校验）。
- 提交前建议本地运行 `swift test --parallel`；涉及 UI / `UIKit` 改动时额外确认 iOS Simulator 构建通过。

## 3. 发版与 OTA 规范（强制）

- **每次 OTA 发布必须递增版本号（`CFBundleShortVersionString`）与构建号（`CFBundleVersion`）**，禁止使用与线上相同或更低的版本号覆盖，否则 SideStore / AltStore 无法识别更新。
- 统一使用 `./scripts/release.sh` 执行发版（不要手动绕过校验直接推脏工作区）：
  - 常规补丁发版：`./scripts/release.sh --patch "更新说明"`
  - 指定版本发版：`./scripts/release.sh 1.1.0 "更新说明"`
  - 立即本地编译并推送 OTA：追加 `--local-ota`（不加时由推送的 `v*` Tag 触发 GitHub Actions 自动发版）。
- 禁止在未提交改动或非 `main` 分支上向线上推送 OTA。

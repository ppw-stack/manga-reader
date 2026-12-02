# MangaReader (iOS / iPadOS)

面向本地收藏与 NAS / 私有云用户的画质优先、零打扰专业漫画阅读器。

- **产品形态**：本地 / NAS / 私有云与网盘专业漫画阅读器（首版完全免费、无内购、无广告、无账号体系、零云端 API 持续成本）
- **目标平台**：iOS 17.0+ / iPadOS 17.0+
- **核心技术栈**：SwiftUI + `@Observable` + SwiftData + CloudKit + ImageIO + Core ML + VisionKit

## 文档

- 完整开发规格文档：[docs/spec.md](docs/spec.md)

## 研发里程碑

1. **Phase 1（MVP 本地闭环）**：Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/PDF 导入 + `ComicInfo.xml` 解析 + 全屏阅读器（单页/双页/条漫、RTL 进度条、ImageIO 防 OOM）+ 存储管理与一键清缓存
2. **Phase 2（私有云与同步）**：SMB / WebDAV / Komga (OPDS-PSE) 流式直读 + Wi-Fi 网页传书 + iCloud 轻量进度同步 + Face ID 隐私书架 + 后台防窥模糊
3. **Phase 3（画质增强与外设）**：端侧 Core ML 超分去噪 + 自动去白边 + Live Text 实况文本 + 蓝牙手柄/键盘翻页映射 + 国内网盘 OpenAPI 接入

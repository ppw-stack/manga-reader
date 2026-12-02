# iOS / iPadOS 专业本地与私有云漫画阅读器 — 开发规格文档 (SPEC)

> **产品形态**：形态 A（本地 / NAS / 私有云与网盘专业漫画阅读器）
> **商业策略**：首版完全免费、无内购、无广告、无账号体系、零云端 API 持续成本
> **目标平台**：iOS 17.0+ / iPadOS 17.0+（原生 SwiftUI + `@Observable` + SwiftData）

---

## 1. 产品边界与非目标（Non-Goals）

*   **核心定位**：面向本地收藏与 NAS/私有云用户的画质优先、零打扰阅读器。
*   **明确不做（首版）**：
    *   不接入任何第三方盗版爬虫图源或内置漫画书城。
    *   不引入账号注册/登录体系（顶部导航栏不放用户头像）。
    *   不接入按量计费的云端大模型翻译 API（查词与翻译统一调用 iOS 原生实况文本 Live Text + 系统翻译）。
    *   不设付费墙、订阅弹窗或广告位。

---

## 2. 技术栈与推荐工程结构

### 2.1 技术选型
*   **UI 框架**：SwiftUI（`NavigationStack`、`TabView`、`.sheet`、`.fullScreenCover`），复杂手势缩放与翻页画布底层桥接 `UIViewRepresentable`（`UIScrollView` / `UIPageViewController`）。
*   **状态与持久化**：Swift Observation (`@Observable`) + `SwiftData`（书架元数据、卷列表、阅读进度、远程源配置）。
*   **跨设备同步**：`CloudKit`（仅同步轻量级阅读页码、书签与收藏索引，不同步漫画大文件）。
*   **压缩包与流式解析**：
    *   ZIP / CBZ：基于 Central Directory 的随机访问解包（支持本地文件与 HTTP Range / SMB 局部字节流直读）。
    *   RAR / CBR：`UnrarKit` 或 `libarchive`（支持流式或按需解压至独立临时缓存目录，便于一键清理）。
    *   PDF：原生 `PDFKit`。
*   **图像处理与端侧 AI**：
    *   解码与防 OOM：`ImageIO` (`CGImageSourceCreateThumbnailAtIndex`) 按屏幕物理像素下采样。
    *   去白边：Core Image / Accelerate 边缘亮度阈值检测。
    *   端侧超分去噪：`Core ML`（集成量化版 Real-CUGAN / Waifu2x 模型，支持保网点降噪）。
    *   文字提取：原生 `VisionKit` (`ImageAnalysisInteraction`) 实现 Live Text 实况文本。
*   **远程协议**：SMB (`AMSMB2` / `libsmb2`)、WebDAV (`URLSession` + XML PROPFIND)、OPDS / OPDS-PSE (Komga / Kavita)、iCloud Drive (`FileManager`)、国内网盘（官方 OpenAPI OAuth 授权流式直读）。

### 2.2 推荐目录结构
```text
MangaReader/
├── App/
│   ├── MangaReaderApp.swift          # 入口、SwiftData 容器、后台防窥模糊监听
│   └── MainTabView.swift             # 3 Tab 悬浮导航框架（书架 / 远程书库 / 设置）
├── DesignSystem/
│   ├── ThemeTokens.swift             # 颜色、圆角、间距、字体与 tabular-nums 规范
│   └── Components/                   # 通用卡片、胶囊标签、进度条、毛玻璃容器
├── Models/
│   ├── ComicSeries.swift             # 作品（系列）模型
│   ├── ComicVolume.swift             # 分卷/单话模型
│   ├── RemoteSource.swift            # NAS / OPDS / 网盘连接配置
│   └── ReaderSettings.swift          # 阅读器偏好（单页/双页/条漫/RTL/超分）
├── Features/
│   ├── Bookshelf/                    # 01 书架主页（网格/列表、筛选、继续阅读、导入）
│   ├── RemoteLibrary/                # 02 远程书库（SMB/Komga/WebDAV/网盘/Wi-Fi 传书）
│   ├── ComicDetail/                  # 03 作品详情（ComicInfo 元数据、简介、卷列表）
│   ├── Reader/                       # 04 沉浸阅读器（全屏画布、RTL 滑块、底部抽屉）
│   └── Settings/                     # 05 设置与存储管理（空间占比条、一键清缓存、隐私锁）
└── Services/
    ├── ArchiveEngine/                # CBZ/CBR/PDF 解析与流式分块读取
    ├── MetadataParser/               # ComicInfo.xml 解析器
    ├── ImagePipeline/                # ImageIO 下采样、LRU 预加载、自动去白边
    ├── SuperResolution/              # Core ML 端侧超分推理队列
    ├── WiFiTransfer/                 # 局域网 HTTP 网页传书服务
    └── StorageManager.swift          # 本地/缓存/缩略图空间统计与清理
```

---

## 3. 设计系统与视觉 Token（定稿浅色极简风）

### 3.1 色彩规范 (`ThemeTokens.swift`)
| Token 名称 | Hex 色值 | 用途说明 |
| :--- | :--- | :--- |
| `canvasBase` | `#F2F2F7` | 主画布背景（书架、远程书库、详情、设置） |
| `surfaceCard` | `#FFFFFF` | 卡片、分组列表、底部抽屉背景 |
| `borderSubtle` | `#E5E7EB` | 卡片 `1px` 细描边与分割线 |
| `readerCanvas` | `#000000` | 阅读器默认全屏画布底色（纯黑 OLED，支持切换护眼灰/白） |
| `textPrimary` | `#111827` | 主标题与正文 |
| `textSecondary` | `#6B7280` | 副标题、页码与元数据 |
| `textMuted` | `#8E8E93` | 分组标题、辅助说明、未激活 Tab |
| `accentPrimary` | `#007AFF` | iOS 系统蓝（主按钮、进度条、激活态） |
| `accentAI` | `#6C5CE7` | 端侧 Core ML 超分专属强调色（`NEURAL` 徽章与开关） |
| `statusSuccess` | `#34C759` | 在线状态点、状态正常、已读徽章 |
| `statusWarning` | `#FF9500` | 临时解压缓存占比、待机状态 |

### 3.2 排版与形状
*   **字体**：系统原生 `.system(...)`（自动匹配 SF Pro + PingFang SC）。
*   **等宽数字**：所有页码（`126 / 186`）、进度百分比（`68%`）、文件大小（`142 MB`）、网络延迟（`12ms`）必须使用 `.monospacedDigit()`。
*   **长书名防截断**：书架卡片与详情页标题强制允许 **2 行完整换行**（`.lineLimit(2)`），严禁中间省略（middle truncation）。
*   **防折行保护**：窄屏按钮与右侧数值（如 `18 MB`、`一键清理临时缓存 (420 MB)`）必须加 `.lineLimit(1)` 与 `.fixedSize(horizontal: true, vertical: false)`。
*   **圆角**：漫画封面 `12pt`（列表小缩略图 `6pt`），卡片与分组容器 `14–16pt`，底部抽屉顶部 `22–24pt`，胶囊标签 `Capsule()`。

### 3.3 SF Symbols 图标映射表
| 业务含义 | 原型图标 | SwiftUI SF Symbol |
| :--- | :--- | :--- |
| 书架 Tab | `local_library` | `books.vertical` / `books.vertical.fill` |
| 远程书库 Tab | `dns` | `server.rack` |
| 设置 Tab | `tune` | `slider.horizontal.3` |
| 隐私保险箱 / 锁 | `lock` | `lock.fill` / `faceid` |
| 网格 / 列表切换 | `grid_view` | `square.grid.2x2` / `list.bullet` |
| 实况文本 (Live Text) | `document_scanner` | `text.viewfinder` |
| 去白边 | `crop` | `crop` |
| 端侧 AI 超分 | `auto_awesome` | `sparkles` |
| 自动滚动 | `motion_photos_on` | `play.circle` |
| 封面偏移校正 | `find_replace` | `rectangle.2.swap` |

---

## 4. 核心数据模型（SwiftData）

```swift
import Foundation
import SwiftData

enum ReadingDirection: String, Codable {
    case rtl        // 日漫右翻（默认自动识别）
    case ltr        // 美漫/国漫左翻
    case webtoon    // 条漫垂直无缝滚动
}

enum SourceProtocol: String, Codable {
    case local, smb, webdav, opds, icloud, aliyun, baidu
}

@Model
final class ComicSeries {
    @Attribute(.unique) var id: UUID
    var title: String
    var author: String
    var summary: String
    var tags: [String]
    var coverCachePath: String?
    var sourceType: SourceProtocol
    var sourceName: String          // 如 "家庭 NAS · 流式直读"
    var defaultDirection: ReadingDirection
    var isPrivateVault: Bool        // 是否归入 Face ID 隐私书架
    var lastReadAt: Date?
    @Relationship(deleteRule: .cascade) var volumes: [ComicVolume] = []
}

@Model
final class ComicVolume {
    @Attribute(.unique) var id: UUID
    var title: String               // 如 "第 4 卷 · 苍穹之翼"
    var volumeNumber: Double
    var fileFormat: String          // "CBZ", "CBR", "ZIP", "PDF"
    var fileSizeBytes: Int64
    var remotePath: String?
    var localCachePath: String?     // 非空表示已离线缓存
    var totalPages: Int
    var currentPage: Int            // 1-based
    var isRead: Bool
    var coverOffset: Int            // 双页模式封面偏移：0, +1, -1
    var series: ComicSeries?

    var progressRatio: Double {
        guard totalPages > 0 else { return 0 }
        return min(max(Double(currentPage) / Double(totalPages), 0), 1)
    }
}

@Model
final class RemoteSource {
    @Attribute(.unique) var id: UUID
    var name: String
    var protocolType: SourceProtocol
    var hostURL: String
    var username: String?           // 密码/Token 存 Keychain，不落明文数据库
    var rootFolderPath: String?
    var lastSyncedAt: Date?
}
```

---

## 5. 五大核心页面交互规格

### 5.1 书架主页（Bookshelf）
*   **导航栏**：使用原生大标题 `.navigationTitle("书架")` + 副标题统计（`24 部作品 · 128 本`），右上角放置 4 个紧凑操作按钮：搜索、Face ID 隐私锁、网格/列表切换、蓝色 `+ 导入` 胶囊（弹出导入 Sheet：系统文件 / AirDrop / Wi-Fi 传书）。**禁止出现用户头像与重复顶栏**。
*   **筛选胶囊栏**：横向滚动胶囊（`全部`、`阅读中`、`合集`、`本地`、`NAS 流式`）。
*   **继续阅读卡片**：置顶展示最近阅读的 1 部作品，左侧 2:3 缩略图，右侧显示作品名、精确计算的页码与百分比（如 `P.126 / 186 · 右翻 (RTL) · 68%`）及蓝色进度条，点击直接拉起全屏阅读器。
*   **作品网格**：iPhone 固定 **3 列**（`12pt` 间距，iPad 自适应 5–6 列）；封面 2:3 比例，右上角半透明格式/云端角标（`CBZ` / `NAS`），底部贴边 `3pt` 蓝色进度条，下方 2 行完整中文书名 + 卷号/进度副标题。

### 5.2 远程书库（Remote Library）
*   **导航栏**：原生大标题 `远程书库` + `6 个在线` 浅蓝徽章，右侧为刷新按钮与 `+ 添加源` 按钮。
*   **分组 1（自托管与局域网）**：卡片展示 `家庭 NAS (SMB)`、`Komga 书库 (OPDS-PSE)`、`WebDAV 服务器`，含在线状态绿/黄点、延迟（`12ms`）、路径摘要与能力标签（`流式直读`、`双向进度同步`）。
*   **分组 2（云盘直连）**：卡片展示 `iCloud Drive`、`阿里云盘`、`百度网盘`。保持卡片精简，仅展示图标、名称、路径摘要与特性胶囊（`免下载直读 CBZ`），**不在列表卡片内嵌缓存进度条**。
*   **分组 3（快捷传书）**：
    *   `Wi-Fi 网页端传书` 卡片：内置原生 `Toggle`，开启后显示局域网 IP（如 `http://192.168.1.10:8888`）与一键复制按钮。
    *   `从系统「文件」App 导入` 入口：调用 `UIDocumentPickerViewController` 支持 `.cbz, .cbr, .zip, .rar, .pdf`。

### 5.3 作品详情（Comic Detail）
*   **沉浸头图**：取作品封面做高斯模糊背景并向下渐变融入 `#F2F2F7`，顶部悬浮圆形毛玻璃返回键与更多键。
*   **Hero 信息区**：左侧 2:3 封面，右侧 `18pt` 加粗标题（平衡换行防孤字）、作者、`ComicInfo.xml` 解析胶囊（`日漫右翻 RTL`、`CBZ`、`连载中 · 12 卷`）及来源标识。
*   **主操作栏**：蓝色全宽胶囊按钮 `继续阅读 · 第 4 卷 (P.42)` + 两个圆形图标按钮（`离线缓存`、`加入合集`）。
*   **简介卡片**：白色圆角卡片，含题材标签与默认 3 行折叠简介（支持 `展开/收起`）。
*   **卷 / 话列表**：支持 `升序/降序` 切换与 `批量管理`；单行展示缩略图、卷名、页数与体积、状态徽章（`未读` / `68%` / `已读`）及右侧缓存状态图标；支持左滑快捷操作（清理本卷缓存 / 标记已读）。

### 5.4 沉浸阅读器（Immersive Reader）
*   **全屏画布**：漫画图像 **Edge-to-Edge 铺满全屏**，无圆角卡片边框、无多余白边；支持双指捏合缩放、双击局部放大与可配置翻页热区。
*   **HUD 显隐**：默认完全隐藏 HUD；轻点屏幕中央平滑淡入/淡出顶部栏与底部控制区。
*   **顶部毛玻璃 HUD**：返回按钮、居中标题 + `RTL 自动` 徽章 + 副标题（`星穹回响 · 第 4 卷 · CBZ 归档`）、右侧 3 个中性圆形按钮（`书签`、`实况文本 Live Text`、`防误触/防截屏锁`）。
*   **底部 RTL 反向进度条**：
    *   日漫 RTL 模式下，左侧端点为总页数（`186`），右侧端点为起始页（`1`）。
    *   蓝色进度填充条**严格锚定右边缘向左延伸**，滑块圆点中心与蓝条左端精确对齐（无空隙）；拖动时上方悬浮实时缩略图预览卡片（`P.42`）。
*   **底部 5 项 Dock 与轻量抽屉**：
    *   Dock 固定 5 项：`阅读模式`、`去白边`、`AI 超分`、`自动滚动`、`更多设置`。
    *   点击某一项展开对应专属轻量抽屉（确保屏幕至少 **60% 以上漫画画面可见**），**各子面板功能互斥不重复**（例如“阅读模式”抽屉仅放 `单页 (RTL) | 跨页双页 | 条漫瀑布流` 分段控件与 `首卷双页偏移校正 (+1/-1)` 开关；“AI 超分”抽屉放 Core ML 开关、保网点开关与 4 档强度滑块）。

### 5.5 设置与存储管理（Settings & Storage）
*   **顶部**：原生大标题 `设置` + 右侧绿色 `状态正常` 胶囊（底部“设置”Tab **默认无常驻蓝点**）。
*   **存储空间与缓存（置顶高亮卡片）**：
    *   总占用（`2.28 GB`）+ 3 段式比例条：本地漫画（蓝）、流式与临时解压缓存（橙）、封面缩略图（灰）。
    *   `一键清理临时缓存 (420 MB)` 按钮（带清理中动画与释放完成反馈）+ `本地离线目录管理` 入口。
*   **阅读与书架偏好**：`默认翻页与热区`、`书架显示双行完整长书名` 开关、`蓝牙手柄与键盘映射`、`端侧 AI 超分`（`NEURAL` 徽章 + `18 MB` 单行不折行）。
*   **同步与隐私安全**：`iCloud 跨设备进度同步`、`生物识别与私密书架 (Face ID)`、`无痕阅读模式`、`多任务后台模糊与防窥`。
*   **外观与关于**：`主题与 App 图标`（支持浅色/深色/OLED 纯黑切换）、`关于与开源许可`、`已就绪存储引擎` 状态胶囊（`SMB 3.0` / `WebDAV` / `Komga / OPDS`），页脚文案：`纯粹离线 · 零追踪 · 零广告 · 免费纯净`。

---

## 6. 核心引擎技术规格

### 6.1 `ComicInfo.xml` 自动解析
*   打开 CBZ/CBR 时优先检查根目录是否存在 `ComicInfo.xml`。
*   解析字段：`Series`、`Title`、`Number`、`Writer`、`Summary`、`Genre`、`PageCount`、`Manga`。
*   若 `Manga == "YesAndRightToLeft"`，自动将该作品默认阅读方向设为 `.rtl`，并在阅读器顶栏点亮 `RTL 自动` 徽章。

### 6.2 ImageIO 防 OOM 与预加载管线
*   严禁直接 `UIImage(data:)` 全量解码超大扫描图（单页 4000×6000 易触发 iOS 内存上限崩溃）。
*   统一使用 `CGImageSourceCreateThumbnailAtIndex`，设置 `kCGImageSourceThumbnailMaxPixelSize` 为屏幕物理长边像素 × 1.5（缩放时按需重解码高清瓦片），并开启 `kCGImageSourceShouldCacheImmediately: true` 在后台线程完成解码。
*   维护基于内存上限（如 150 MB）的 `NSCache` 滑动窗口，预加载当前页前后 `[-1, +3]` 页。

### 6.3 端侧 Core ML 超分管线
*   使用 `MLModelConfiguration` 配置 `computeUnits = .all`（优先走 Apple Neural Engine）。
*   输入图像按 256×256 或 512×512 分块（Tile + Overlap Padding）异步推理后拼接，避免大图峰值内存溢出；提供“保留网点（仅降噪不放大）”模式防止黑白日漫网点糊化。

---

## 7. 研发里程碑与上架合规清单

### 7.1 分阶段里程碑
1.  **Phase 1（MVP 本地闭环）**：Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/PDF 导入 + `ComicInfo.xml` 解析 + 全屏阅读器（单页/双页/条漫、RTL 进度条、ImageIO 防 OOM）+ 存储管理与一键清缓存。
2.  **Phase 2（私有云与同步）**：SMB / WebDAV / Komga (OPDS-PSE) 流式直读 + Wi-Fi 网页传书 + iCloud 轻量进度同步 + Face ID 隐私书架 + 后台防窥模糊。
3.  **Phase 3（画质增强与外设）**：端侧 Core ML 超分去噪 + 自动去白边 + Live Text 实况文本 + 蓝牙手柄/键盘翻页映射 + 国内网盘 OpenAPI 接入。

### 7.2 App Store 审核合规清单（Guideline 5.2）
*   [ ] **演示素材零版权风险**：App Store 截图、预览视频及测试包内置示例漫画，必须 100% 使用原创无版权作品（如原型中的《星穹回响》等），严禁出现任何知名日漫/韩漫/美漫画面或名称。
*   [ ] **隐私声明准确**：`Info.plist` 完整声明 `NSFaceIDUsageDescription`、`NSLocalNetworkUsageDescription`（用于 SMB 与 Wi-Fi 传书）；App Store Connect 隐私标签如实填写“不收集任何用户数据”。
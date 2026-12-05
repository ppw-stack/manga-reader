# iOS / iPadOS 专业本地与私有云漫画阅读器 — 开发规格文档 (SPEC v1.1)

> **版本状态**：v1.1（7 屏原型定稿修订版，可直接用于 Xcode / AI 编程工具分模块开发）
> **产品形态**：形态 A（本地 / NAS / 私有云与网盘专业漫画阅读器）
> **商业策略**：首版完全免费、无内购、无广告、无账号体系、零云端 API 持续成本
> **目标平台**：iOS 17.0+ / iPadOS 17.0+（原生 SwiftUI + `@Observable` + SwiftData）

---

## 1. 产品边界与非目标（Non-Goals）

*   **核心定位**：面向本地收藏与 NAS/私有云用户的画质优先、零打扰阅读器。
*   **明确不做（首版）**：
    *   不接入任何第三方盗版爬虫图源或内置漫画书城。
    *   不引入账号注册/登录体系（顶部导航栏禁止出现用户头像）。
    *   不接入按量计费的云端大模型翻译 API（查词与翻译统一调用 iOS 原生实况文本 Live Text + Apple 翻译）。
    *   不设付费墙、订阅弹窗或广告位。
    *   不劫持系统音量键翻页（严格遵守 App Store Guideline 2.5.9）。

---

## 2. 技术栈与工程目录结构

### 2.1 技术选型
*   **UI 框架**：SwiftUI（`NavigationStack`、`TabView`、`.sheet`、`.fullScreenCover`），复杂手势缩放与翻页画布底层桥接 `UIViewRepresentable`（`UIScrollView` / `UIPageViewController`）。
*   **状态与持久化**：Swift Observation (`@Observable`) + `SwiftData`（书架元数据、卷列表、阅读进度、远程源配置）。
*   **凭证安全**：`Keychain`（所有 SMB/WebDAV 密码、Komga API Key 与网盘 OAuth Token **严禁明文存入 SwiftData**）。
*   **跨设备同步（路线图待开发）**：当前版本仅通过本地持久化 `SwiftData` 容器（`ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)`）存储数据，尚未接入 `CloudKit`；后续规划接入 `CloudKit` 同步轻量级阅读页码、书签与收藏索引（不同步漫画大文件）。
*   **压缩包与流式解析**：
    *   ZIP / CBZ：基于 Central Directory 的随机访问解包（支持本地文件与 HTTP Range / SMB 局部字节流直读）。
    *   RAR / CBR：`UnrarKit` 或 `libarchive`（不支持远程随机跳页，需按需下载缓存至独立临时目录；导入本地时提供无损重打包为 CBZ 选项）。
    *   PDF：原生 `PDFKit`。
*   **图像处理与端侧 AI**：
    *   解码与防 OOM：`ImageIO` (`CGImageSourceCreateThumbnailAtIndex`) + `autoreleasepool`。
    *   去白边：Core Image / Accelerate 边缘亮度阈值检测。
    *   端侧超分去噪：`Core ML`（量化版 Real-CUGAN / Waifu2x，支持保网点降噪）。
    *   文字提取：原生 `VisionKit` (`ImageAnalysisInteraction`) 实现 Live Text 实况文本。
*   **远程协议**：SMB (`AMSMB2` / `libsmb2`)、WebDAV (`URLSession` + PROPFIND)、OPDS / OPDS-PSE (Komga / Kavita)、iCloud Drive (`FileManager`)、光鸭网盘（`guangyapan`）。（阿里云盘、百度网盘等其他国内网盘暂未接入，列为后续排期项。）

### 2.2 推荐目录结构
```text
MangaReader/
├── App/
│   ├── MangaReaderApp.swift          # 入口、SwiftData 容器、多任务后台防窥模糊监听
│   └── MainTabView.swift             # 3 Tab 悬浮导航框架（书架 / 远程书库 / 设置）
├── DesignSystem/
│   ├── ThemeTokens.swift             # 浅色主界面 Token + 深色阅读器 HUD Token
│   └── Components/                   # 通用卡片、胶囊标签、RTL 滑块、毛玻璃抽屉
├── Models/
│   ├── ComicSeries.swift             # 作品（系列）模型
│   ├── ComicVolume.swift             # 分卷/单话模型
│   ├── RemoteSource.swift            # NAS / OPDS / 网盘连接配置
│   └── ReaderSettings.swift          # 阅读器偏好（单页/双页/条漫/RTL/超分/热区）
├── Features/
│   ├── Bookshelf/                    # 01 书架主页（网格/列表双视图、筛选、继续阅读、导入）
│   ├── RemoteLibrary/                # 02 远程书库 + 03 远程目录树浏览器 + 添加源表单
│   ├── ComicDetail/                  # 04 作品详情（ComicInfo 元数据、简介、卷列表）
│   ├── Reader/                       # 06/07 沉浸阅读器（全屏画布、互斥状态机、5 个子抽屉）
│   └── Settings/                     # 08 设置与存储管理（空间占比条、一键清缓存、热区/手柄）
└── Services/
    ├── ArchiveEngine/                # 魔数嗅探、自然排序、CBZ/CBR/PDF 解析与重打包
    ├── MetadataParser/               # ComicInfo.xml 解析器
    ├── ImagePipeline/                # ImageIO 下采样、条漫分片切片、LRU 预加载、自动去白边
    ├── SuperResolution/              # Core ML 端侧超分分块推理队列
    ├── WiFiTransfer/                 # 局域网 HTTP 网页传书服务
    └── StorageManager.swift          # 本地/缓存/缩略图空间统计与一键清理
```

---

## 3. 设计系统与视觉 Token（浅色主界面 + 深色阅读器 HUD）

### 3.1 浅色主界面 Token（书架 / 远程书库 / 目录树 / 详情 / 设置）
| Token 名称 | Hex 色值 | 用途说明 |
| :--- | :--- | :--- |
| `canvasBase` | `#F2F2F7` | 主画布背景（统一全站浅色页面，禁用偏紫底色） |
| `surfaceCard` | `#FFFFFF` | 卡片、分组列表、目录行背景 |
| `borderSubtle` | `#E5E7EB` | 卡片 `1px` 细描边与分割线 |
| `textPrimary` | `#111827` | 主标题与正文 |
| `textSecondary` | `#6B7280` | 副标题、页码与元数据 |
| `textMuted` | `#8E8E93` | 分组标题、辅助说明、未激活 Tab |
| `accentPrimary` | `#007AFF` | iOS 系统蓝（主按钮、进度条、流式标签、激活态） |
| `statusSuccess` | `#34C759` | 在线状态点、状态正常、`已读` 徽章 |
| `statusWarning` | `#FF9500` | 临时解压缓存占比、`需下载后解压` 徽章、待机状态 |

### 3.2 深色阅读器 HUD Token（避免暗光阅读刺眼）
| Token 名称 | 色值 | 用途说明 |
| :--- | :--- | :--- |
| `readerCanvasOLED` | `#000000` | 默认纯黑 OLED 画布背景（支持在更多设置切护眼灰/浅白） |
| `readerHudSurface` | `rgba(28, 30, 36, 0.85)` | 顶栏、浮动 RTL 进度条、底部 Dock 毛玻璃底色 |
| `readerDrawerSurface` | `rgba(28, 30, 36, 0.92)` | 底部展开子抽屉毛玻璃底色（配 `1px` `white/10` 描边） |
| `readerTextPrimary` | `#F5F7FA` | 深色 HUD 主标题与激活文字 |
| `readerTextSecondary` | `#9CA3AF` | 深色 HUD 副标题与未激活图标 |
| `readerAccentBlue` | `#0A84FF` | iOS 深色系统蓝（RTL 进度条、激活模式） |
| `readerAccentAI` | `#7C3AED` / `#8B5CF6` | 端侧 Core ML 超分专属强调色（仅在开启或激活 AI 抽屉时点亮） |

### 3.3 排版、形状与 SF Symbols 映射
*   **等宽数字**：所有页码（`126 / 186`）、百分比（`68%`）、体积（`158 MB`）、延迟（`12ms`）强制使用 `.monospacedDigit()`。
*   **长书名防截断**：书架卡片与详情标题允许 **2 行完整换行**（`.lineLimit(2)`），严禁中间省略。
*   **防折行保护**：窄屏按钮与右侧数值（如 `18 MB`、`一键清理临时缓存 (420 MB)`）加 `.lineLimit(1)` 与 `.fixedSize(horizontal: true, vertical: false)`。
*   **SF Symbols 统一映射**：
    *   底部主 Tab：书架 `books.vertical` / 远程书库 `server.rack` / 设置 `slider.horizontal.3`（设置 Tab 默认无常驻蓝点）。
    *   离线缓存状态（与“已读”彻底解耦）：已离线缓存 `arrow.down.circle.fill`（浅蓝圆底 `#007AFF`）、仅云端流式 `icloud.and.arrow.down`（灰 `#9CA3AF`）、非流式需下载 `arrow.down.circle`（琥珀 `#FF9500`）。
    *   阅读器顶栏：书签 `bookmark`、实况文本 `text.viewfinder`、防误触/防截屏锁 `lock`。
    *   阅读器 Dock 5 项：阅读模式 `book.pages`、去白边 `crop`、AI 超分 `sparkles`、自动滚动 `play.circle`、更多设置 `slider.horizontal.3`。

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
    case local, smb, webdav, opds, kavita, icloud, guangyapan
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
    var fileFormat: String          // "CBZ", "CBR", "ZIP", "PDF", "7Z"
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

    var progressPercent: Int {
        Int((progressRatio * 100).rounded())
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

## 5. 页面架构、二级状态流与导航边界

### 5.1 根级导航边界
*   **3 个独立栈**：`书架`、`远程书库`、`设置` 各自维护独立 `NavigationStack`。
*   **栈内 Push**：`作品详情`、`远程目录树浏览器`、`本地离线目录管理`、`自定义热区与手柄映射` 均采用 `NavigationStack` 推入，保留系统左滑返回。
*   **全屏覆盖**：`沉浸阅读器` 必须从根视图通过 `.fullScreenCover` 弹出，彻底隐藏 TabBar 并接管状态栏与 Home Indicator。
*   **模态 Sheet / Alert**：`添加远程源`、`合集选择` 走 `.sheet`；`+ 导入` 走 `.confirmationDialog` + `.fileImporter`；`.cbr` 重打包提示走 `.alert`。

### 5.2 七屏定稿规格与二级状态流

1.  **书架主页（`01-bookshelf-light`）**
    *   单行大标题 `书架` + 统计副标题，右侧 4 个紧凑操作按钮（搜索、Face ID 隐私锁、网格/列表切换、蓝色 `+ 导入`）。
    *   筛选胶囊栏（`全部` / `阅读中` / `合集` / `本地` / `NAS 流式`）+ 置顶 `继续阅读` 卡片（页码与百分比严格由模型实时计算，如 `P.126 / 186 · 68%`）。
    *   **网格视图**：iPhone 3 列（2:3 封面、格式角标、底部 3pt 进度条、2 行完整书名）。
    *   **二级流 · 列表视图（List View）**：切换后以 `LazyVStack` 展示，左侧 2:3 缩略图，右侧支持 **2–3 行完整中文长书名** + 格式/来源胶囊 + 进度条，专治 `[汉化组][作者]` 超长文件名。
    *   **二级流 · 导入与重打包**：点 `+ 导入` 弹出系统操作表（系统“文件” / AirDrop / Wi-Fi 传书）；导入 `.cbr`/`.rar` 时弹窗询问“无损重打包为 CBZ（打开更快） / 保留原格式”并支持记住选择。

2.  **远程书库（`02-remote-library-light`）**
    *   单行大标题 `远程书库` + `6 个在线` 徽章，右侧刷新与 `+ 添加源`。
    *   分组 1（自托管与局域网）：SMB、Komga (OPDS-PSE)、WebDAV 卡片（含在线点、延迟、能力胶囊）。
    *   分组 2（云盘直连）：iCloud Drive、光鸭网盘（保持精简卡片，**不内嵌缓存进度条**；其他国内网盘如阿里云盘、百度网盘暂未接入，后续按需排期）。
    *   分组 3（快捷传书）：`Wi-Fi 网页端传书`（原生 `Toggle` + 局域网 IP + 一键复制）与 `从系统「文件」App 导入`。
    *   **二级流 · 添加远程源表单**：`.sheet` 原生 `Form`，支持协议切换、连通性测试，凭证写入 Keychain。

3.  **远程目录树浏览器（`03-remote-nas-browser`）**
    *   单行浅色 iOS 导航栏（返回 + 源名称 + 在线延迟 + 搜索/排序/更多），下方为横向可滚动面包屑路径（`根目录 › Comics › 科幻单行本`）与 `缓存本目录` 按钮。
    *   保留 NAS/网盘原始文件夹结构，清晰区分 **`CBZ 流式秒开` / `PDF 流式`**（蓝色）与 **`需下载后解压`**（琥珀色，针对 `.cbr` / 固实 `.cb7`）。
    *   **边界态**：点击非流式文件弹出紧凑下载进度条，缓存完成后自动打开阅读器；源离线时支持仅筛选查看已离线缓存的卷。

4.  **作品详情（`04-manga-detail-light`）**
    *   封面高斯模糊渐变头图 + 2:3 封面 + `18pt` 平衡换行标题 + 作者 + `ComicInfo.xml` 元数据胶囊 + 来源标识。
    *   主操作栏：`继续阅读 · 第 4 卷 (P.126)` + `离线缓存` + `加入合集`；下方为可折叠 3 行简介卡片与支持升序/降序/批量管理的卷列表（支持左滑清理单卷缓存或标记已读）。

5.  **沉浸阅读器与互斥状态机（`06-immersive-reader-dark-hud` & `07-immersive-reader-dark-ai-drawer`）**
    *   **画布规范**：单页/双页强制使用 **Aspect Fit（完整居中，绝不裁切对白框）**；条漫模式采用宽度铺满、高度自适应垂直拼接。
    *   **互斥状态机（严禁浮层叠罗汉）**：
        ```swift
        enum ReaderOverlayState: Equatable {
            case hidden                      // 纯净全屏阅读，无任何遮挡
            case hudOnly                     // 轻点屏幕中央：顶栏 + RTL 进度条 + 底部 Dock
            case drawer(ReaderDockTab)       // 点 Dock 任意项：自动隐藏进度条，仅显示顶栏 + 对应子抽屉 + Dock
        }

        enum ReaderDockTab: Hashable {
            case readingMode                 // 单页 (RTL) | 跨页双页 | 条漫瀑布流 + 首卷双页偏移校正 (+1/-1)
            case cropBorders                 // 自动去除扫描白边开关 + 裁切容差滑块
            case aiSuperRes                  // Real-CUGAN 开关 + 轻度/标准/强力 + 保留漫画网点(仅增强不放大) + 长按对比原图
            case autoScroll                  // 播放/暂停 + 无级速度滑块 + 睡前定时自动停止 (15/30/60 分钟)
            case moreSettings                // 画布背景色(OLED纯黑/护眼灰/浅白) + 屏幕常亮 + 方向锁定 + 热区快捷入口
        }
        ```
    *   **RTL 反向进度条**：左端总页数（`186`），右端起始页（`1`），蓝色填充条严格锚定右边缘向左延伸，滑块中心与蓝条左端零间隙对齐。
    *   **AI 角标动态联动**：开启“保留漫画网点（仅增强不放大）”时，画布左上角显示 `REAL-CUGAN 1× 增强`；关闭时显示 `REAL-CUGAN 2× 超分`；提供右下角 `长按画面对比原图` 浮标。

6.  **设置与存储管理（`08-settings-storage-light`）**
    *   置顶存储卡片：总占用 + 3 段式比例条（本地漫画蓝 / 临时解压缓存橙 / 封面缩略图灰）+ `一键清理临时缓存`（带清理中动画与释放反馈）+ `本地离线目录管理`。
    *   阅读与书架偏好：默认翻页与热区（二级页提供分页/条漫独立 3×3 九宫格热区预设）、书架双行完整长书名开关、蓝牙手柄与键盘映射（二级页支持点选动作按键录制）、端侧 AI 超分（`NEURAL` + `18 MB` 单行不折行）。
    *   同步与隐私安全：iCloud 进度同步（路线图待开发）、生物识别与私密书架 (Face ID)、无痕阅读模式、多任务后台模糊与防窥。
    *   外观与关于：主题与 App 图标、关于与开源许可、已就绪存储引擎胶囊、页脚文案：`纯粹离线 · 零追踪 · 零广告 · 免费纯净` / `专为漫画收藏者打造的画质优先本地与私有云阅读器`。

7.  **空状态（Empty State）**
    *   首次安装书架为空时，居中显示轻引导卡片，直接提供两个主按钮：`从「文件」导入` 与 `连接 NAS / 网盘`。

---

## 6. iPadOS 与横屏大屏适配规则

基于 `horizontalSizeClass == .regular` 自动启用大屏布局：
*   **书架网格**：竖屏 4 列、横屏 5–6 列自适应网格，保持 `2:3` 封面比例与 `16pt` 间距。
*   **横屏双页阅读器**：
    *   iPad 横屏默认自动切入**跨页双页模式**，支持一键调节**首卷封面偏移校正（`+1 / -1`）**以对齐跨页彩绘。
    *   **宽图跨页自动独占**：解码获取页面宽高比，当 `width > height` 时自动单页居中独占整屏，不强行与下一页拼合。
    *   支持双页中缝间距（无缝拼接 / 模拟书脊微距）调节。

---

## 7. 核心底层工程红线（必守）

1.  **ImageIO 下采样 + `autoreleasepool`（防 OOM 闪退）**
    *   严禁直接 `UIImage(data:)` 全量解码超大扫描图（数张 4K 跨页即可占满内存触发 Jetsam 杀进程）。
    *   统一使用 `CGImageSourceCreateThumbnailAtIndex`，设置 `kCGImageSourceThumbnailMaxPixelSize` 为屏幕物理长边 × 1.5（双指放大时按需重解码高清瓦片），开启 `kCGImageSourceShouldCacheImmediately: true` 在后台队列解码，批处理循环必须包裹 `autoreleasepool`。
    *   维护基于内存上限（150 MB）的 `NSCache` 滑动窗口，预加载当前页前后 `[-1, +3]` 页。
2.  **超长条漫分片切片（规避 Metal 16,384 px 纹理硬上限）**
    *   单张高度超过阈值的条漫，必须在后台管线中预先按安全高度（`2048 px` 或 `4096 px`）切片落盘缓存，前台通过 `LazyVStack` 按视口复用，严禁直接渲染整张超长图。
3.  **压缩包解析 4 项防御**
    *   **魔数嗅探**：通过文件头字节（`PK\x03\x04` vs `Rar!`）而非扩展名判断真实格式，兼容误改后缀为 `.cbz` 的 RAR 包。
    *   **垃圾过滤与自然排序**：强制过滤 `__MACOSX/`、`._*`、`.DS_Store`，图片页序强制使用 `localizedStandardCompare`（确保 `10.jpg` 排在 `9.jpg` 之后）。
    *   **`ComicInfo.xml` 优先解析**：读取 `Series`、`Writer`、`Summary`、`Genre`、`Manga`；若 `Manga == "YesAndRightToLeft"`，自动设为 `.rtl` 并点亮顶栏 `RTL 自动` 徽章。
    *   **固实 7Z / CBR 降级**：远程非流式压缩包自动降级为先下载到本地缓存再解压。
4.  **双向进度同步防回退**
    *   对接 Komga / Kavita（及后续接入的 CloudKit 同步）时，严格执行**“绝不将服务端已标记为‘已读完’的作品倒退覆盖为‘阅读中’”**。
5.  **Core ML 端侧超分分块推理**
    *   配置 `computeUnits = .all` 优先走 Neural Engine；大图按 `512×512`（带 Overlap Padding）分块异步推理拼接，避免峰值内存暴涨。

---

## 8. 研发里程碑与上架合规清单

### 8.1 分阶段里程碑
1.  **Phase 1（MVP 本地闭环）**：Design System + 3 Tab 主框架 + 本地 CBZ/ZIP/PDF 导入（含 CBR 重打包）+ `ComicInfo.xml` 解析 + 全屏深色 HUD 阅读器（Aspect Fit、RTL 滑块、ImageIO 防 OOM、条漫切片）+ 存储管理与一键清缓存。
2.  **Phase 2（私有云与同步）**：SMB / WebDAV / Komga (OPDS-PSE) 流式直读 + 远程目录树浏览器 + Wi-Fi 网页传书 + Face ID 隐私书架 + 后台防窥模糊 + iPad 横屏双页适配。（注：CloudKit 轻量进度同步列为路线图待开发项，当前仅使用本地持久化 SwiftData 容器。）
3.  **Phase 3（画质增强与外设）**：端侧 Core ML 超分去噪（含保网点与长按对比）+ 自动去白边 + Live Text 实况文本 + 蓝牙手柄/键盘映射 + iCloud Drive 与光鸭网盘接入（阿里云盘、百度网盘暂未接入，后续按需排期）。

### 8.2 App Store 合规清单
*   [ ] **Zero-IP 素材（Guideline 5.2）**：Xcode 内置示例漫画、测试样本与 App Store 截图/视频必须 100% 使用原创无版权作品（如《星穹回响》等），严禁出现任何知名版权漫画。
*   [ ] **不劫持硬件键（Guideline 2.5.9）**：严禁使用系统音量键翻页。
*   [ ] **隐私权限声明**：`Info.plist` 完整声明 `NSFaceIDUsageDescription`、`NSLocalNetworkUsageDescription`（SMB 与 Wi-Fi 传书）；隐私标签如实填写“不收集任何用户数据”。
*   [ ] **中国大陆区上架前置**：若计划上架中国大陆区 App Store，因具备联网功能，需提前办理 **ICP 域名备案、工信部 APP 备案及软件著作权**。
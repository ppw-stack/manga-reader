# iOS / iPadOS 专业漫画阅读器 — v1.2 增量开发规格文档 (SPEC v1.2)

> **前置依赖**：基于 `SPEC.md`（v1.1）已完成本地/私有云阅读闭环、深色互斥 HUD、ImageIO 防 OOM 管线与 Core ML 端侧超分。
> **版本定位**：补齐调研报告中延后的高价值体验拼图，强化 iPhone 竖屏读日漫手感、iPad 外设交互与二次元进度追踪生态；继续坚持**完全免费、无广告、纯本地隐私优先**原则。

---

## 1. v1.2 增量功能总览

| 模块 | 增量功能 | 适用设备 | 解决的核心痛点 | 侵入度（对 v1.1 UI） |
| :--- | :--- | :--- | :--- | :--- |
| **阅读器增强** | 竖屏宽图跨页自动拆页 | iPhone / iPad 竖屏 | 手机竖屏看日漫双页跨页图时文字过小看不清 | 低（归入「阅读模式」子抽屉） |
| **阅读器增强** | 长按临时放大镜 & 跨页速览 | iPhone / iPad | 局部小字注音/拟声词放大繁琐，不想破坏当前缩放比例 | 极低（纯手势，无新增常驻按钮） |
| **阅读器增强** | 拟真卷页翻页动画（Page Curl） | iPhone / iPad | 部分单行本用户偏好传统纸书翻页质感 | 低（归入「阅读模式」子抽屉） |
| **外设交互** | Apple Pencil Pro 捏合/轻点手势 *（延后至后续版本，当前未实现）* | iPadOS 17.5+ | iPad 手写笔用户不放下笔即可翻页或呼出工具栏 | 极低（归入「外接设备」设置页） |
| **追踪与刮削** | Bangumi / AniList 进度追踪 | 全平台 | 核心漫画玩家希望看完自动同步追番/阅读进度 | 中（设置页授权 + 详情页绑定入口） |
| **追踪与刮削** | 外部元数据刮削（无 XML 兜底） | 全平台 | 大量民间打包 CBZ 缺少 `ComicInfo.xml`，缺乏作者/简介/标签 | 中（详情页右上角菜单触发） |
| **书架与统计** | 智能合集 & 纯本地阅读统计 | 全平台 | 藏书量破百后手动分类耗时；用户希望回顾阅读习惯 | 低（书架筛选胶囊 + 设置页入口） |

---

## 2. 阅读体验深度增强（Reader Ergonomics）

### 2.1 竖屏宽图跨页自动拆页（Auto-Split Wide Spreads）
*   **触发条件**：当前处于**单页模式**且设备为竖屏（或视口宽 < 高），且开关 `autoSplitWideSpreads` 开启。
*   **判定阈值**：通过 ImageIO 读取原始图像尺寸（不触发全量解码），当 `width / height >= 1.15` 时判定为双页跨页图。
*   **虚拟页码映射（Virtual Page Index）**：
    *   不修改底层压缩包文件，在内存中构建 `DisplayPage` 映射表，将 1 张物理宽图拆分为 2 个逻辑显示页（左半页、右半页）。
    *   **顺序遵循阅读方向**：
        *   **RTL（日漫右翻）**：先显示**右半页**，再显示**左半页**。
        *   **LTR（美漫/国漫左翻）**：先显示**左半页**，再显示**右半页**。
    *   **进度持久化**：存入 SwiftData 与同步至 iCloud/Komga 时，始终映射回**物理页码（`physicalPageIndex`）**，避免跨设备（如 iPhone 竖屏切 iPad 横屏）页码错乱。
*   **手势联动**：在被拆分的任意半页上，支持**长按画布底部提示条或双指捏合缩小**临时查看完整跨页原图。

### 2.2 长按临时放大镜（Loupe）与手势防冲突
*   **交互逻辑**：阅读器隐藏 HUD 状态（`.hidden`）下，单指长按画面 `0.35s` 触发圆形/圆角矩形悬浮放大镜（默认 `2.2×` 局部高清放大，中心带轻微偏移以防手指遮挡视线），松手即消失。
*   **与 Live Text / 超分对比的手势隔离**：
    *   当用户主动点亮顶栏 **Live Text（实况文本）** 模式时，长按优先交给系统 `VisionKit` 选字，自动挂起放大镜。
    *   当底部 **AI 超分抽屉** 展开时，长按画布执行「A/B 对比原图」，不触发放大镜。

### 2.3 拟真卷页动画（Page Curl）
*   **实现方式**：在阅读器「阅读模式」子抽屉新增「翻页动画」选项：`平滑滑动（默认）` | `无动画（极速）` | `拟真卷页`。
*   **底层桥接**：选择 `拟真卷页` 时，底层画布切换为 `UIPageViewController(transitionStyle: .pageCurl)`。
*   **日漫 RTL 适配**：RTL 模式下强制将书脊（`spineLocation`）逻辑与翻页数据源方向反转，确保从左向右滑动/点击左侧为“向后翻下一页”。
*   *限制说明*：条漫瀑布流模式（`.webtoon`）下自动置灰隐藏卷页选项。

### 2.4 iPad Apple Pencil Pro 交互（iPadOS 17.5+，后续版本计划）
> **当前实现状态**：已移至后续版本计划。当前 `ReaderInputController` 仅实现外接键盘与蓝牙手柄（`GCController`）映射，尚未接入 Apple Pencil Pro 手势绑定。

*   规划使用 SwiftUI 原生 `.onPencilDoubleTap` 与 `.onPencilSqueeze` 修饰符：
    *   **轻点两下（Double Tap）**：默认映射为「下一页」（可在设置页自定义为上一页 / 切换 HUD / 开关放大镜）。
    *   **捏合（Squeeze）**：默认呼出/隐藏阅读器顶部与底部 HUD 控制栏。

---

## 3. 外部进度追踪与元数据刮削（Tracking & Metadata）

### 3.1 Bangumi / AniList 第三方进度追踪
*   **认证与安全**：
    *   使用系统原生 `ASWebAuthenticationSession` 完成 OAuth 2.0 授权。
    *   `access_token` 与 `refresh_token` **强制存入 iOS Keychain**，严禁写入 SwiftData 或 UserDefaults。
*   **绑定与同步机制**：
    *   在「作品详情页」元数据区下方新增紧凑胶囊入口：`关联 Bangumi / AniList`（已关联时显示条目评分与当前同步卷/话数）。
    *   **触发时机**：仅在用户**读完一卷/一话**或**退出阅读器**时异步推送进度，避免翻页期间高频请求 API。
    *   **防倒退铁律**：沿用 v1.1 同步红线——若远端（Bangumi/AniList）记录的已读进度高于本地，弹窗询问「拉取远端进度」或「忽略」，**绝不自动用本地低进度覆盖远端高进度**。
    *   **无痕模式隔离**：开启「无痕阅读模式」或阅读「Face ID 隐私书架」内作品时，**强制阻断**一切第三方追踪上报。

### 3.2 外部元数据刮削（无 `ComicInfo.xml` 兜底）
*   **适用场景**：用户导入的本地/NAS 压缩包缺少 `ComicInfo.xml`，仅有文件名（如 `[XX汉化][星野葵] 星穹回响 Vol.04 [DL版].cbz`）。
*   **文件名清洗管线**：通过正则剥离方括号/圆括号内的汉化组、分辨率、版本标签与卷号后缀，提取纯净作品名作为检索关键词。
*   **数据源**：复用 Bangumi API / AniList GraphQL API 检索漫画条目。
*   **预览确认（防误刮）**：在作品详情页右上角 `···` 菜单点击「刮削元数据」→ 展示候选匹配列表（封面 + 标题 + 作者 + 发行年份）→ 用户确认后写入本地 `ComicSeries`（不破坏原始 NAS 压缩包文件）。

---

## 4. 书架智能组织与纯本地阅读统计

### 4.1 智能合集（Smart Collections）
*   在书架筛选胶囊栏点击 `合集` 后，顶部展示「智能合集」与「手动合集」两个分组。
*   内置 3 个零配置智能合集，并支持用户自定义组合条件（标签、来源、阅读状态、文件格式）：
    *   `近期未读完`（`0% < progress < 100%` 且 30 天内读过）
    *   `本地离线可读`（存在 `localCachePath != nil` 的卷，方便登机/断网前一键查看）
    *   `日漫单行本`（`defaultDirection == .rtl`）

### 4.2 纯本地阅读统计（Local Reading Stats）
*   **隐私承诺**：100% 本地计算与存储，绝不上传任何阅读行为数据；「无痕阅读模式」与「隐私书架」下的阅读时长**不计入统计**。
*   **统计维度**（入口位于设置页「存储空间与缓存」下方或书架顶栏菜单）：
    *   总阅读时长、累计翻阅页数、已读完卷数。
    *   近 90 天阅读活跃热力图（类似 GitHub Contribution Grid，使用 `#007AFF` 不同透明度阶梯）。
    *   最常阅读标签分布（基于 `ComicSeries.tags` 聚合）。

---

## 5. SwiftData 增量模型变更（v1.1 → v1.2 轻量迁移）

所有新增字段均提供默认值或设为 Optional，确保支持 SwiftData **轻量级自动迁移（Lightweight Migration）**，不破坏 v1.1 老用户书库。

```swift
// 1. 新增：第三方追踪绑定模型
@Model
final class TrackingBinding {
    @Attribute(.unique) var id: UUID
    var provider: String            // "bangumi" | "anilist"
    var remoteSubjectID: String     // 远端条目 ID
    var remoteTitle: String
    var lastSyncedChapter: Double
    var lastSyncedAt: Date?
    var series: ComicSeries?
}

// 2. 新增：纯本地阅读流水（用于统计与热力图）
@Model
final class ReadingSessionLog {
    @Attribute(.unique) var id: UUID
    var seriesID: UUID
    var volumeID: UUID
    var startedAt: Date
    var durationSeconds: Int
    var pagesRead: Int
}

// 3. 新增：智能合集规则
@Model
final class SmartCollection {
    @Attribute(.unique) var id: UUID
    var name: String
    var iconName: String            // SF Symbol 名称
    var filterRuleJSON: Data        // 序列化的谓词条件
    var sortOrder: Int
}

// 4. 增量扩展 ReaderSettings（UserDefaults）
// 已实现持久化：
// - autoSplitWideSpreads: Bool = true
// - pageTransitionStyle: String = "slide" // "slide" | "none" | "pageCurl"
//
// 规划项（当前版本尚未在 ReaderSettings 中定义持久化键，随后续版本补齐）：
// - enableLongPressLoupe: Bool = true
// - pencilDoubleTapAction: String = "nextPage"
// - pencilSqueezeAction: String = "toggleHUD"
```

---

## 6. UI / UX 增量入口映射（零破坏现有 7 屏布局）

为了保持 v1.1 极简克制的视觉密度，v1.2 **不新增底部主 Tab**，所有增量功能严格挂载到现有入口：

1.  **阅读器「阅读模式」子抽屉**（`06-immersive-reader-dark-hud`）：
    *   在「首卷双页偏移校正」下方，仅当竖屏单页时显示 `竖屏宽图自动拆页` 开关；底部增加一行紧凑的 `翻页动画` 分段选择（滑动 / 无 / 卷页）。
2.  **作品详情页**（`04-manga-detail-light`）：
    *   右上角 `···` 菜单新增：`刮削元数据`、`关联 Bangumi / AniList`、`查看阅读统计`。
    *   已关联追踪时，在「来自：家庭 NAS」下方增加一行轻量化同步徽章（点击可手动同步或解绑）。
3.  **设置页**（`08-settings-storage-light`）：
    *   「阅读与书架偏好」→ 当前仍保留 `蓝牙手柄与键盘映射`（仅支持外接键盘与 `GCController` 手柄）；`外接设备与 Apple Pencil` 及 Pencil Pro 手势配置随后续版本一并接入。
    *   「同步与隐私安全」新增：`第三方进度追踪（Bangumi / AniList）` 行（展示已授权账号数）与 `本地阅读统计` 行。

---

## 7. v1.2 工程红线与验收清单

*   [ ] **拆页内存安全**：竖屏拆页必须基于 ImageIO 读取的 `CGImage` 做区域裁剪（`cropping(to:)`），严禁将同一张 4K 跨页图重复解码两份占满内存；切页离开后立即释放。
*   [ ] **卷页动画与高刷流畅度**：`UIPageViewController` 卷页切换时，下一页图片必须已命中 LRU 内存缓存，防止主线程同步解码导致卷页卡顿。
*   [ ] **隐私强隔离**：开启无痕模式或打开 `isPrivateVault == true` 的作品时，单元测试必须验证 `ReadingSessionLog` **零写入**且 Bangumi/AniList 网络层 **零请求**。
*   [ ] **OAuth 容错**：Token 过期时自动静默刷新；刷新失败或无网络时，将待同步进度写入本地轻量队列，联网后自动重试，绝不弹窗打断阅读。
*   [ ] **无损迁移验收**：从 v1.1 数据库升级至 v1.2 后，现有书架、阅读进度、NAS 连接与缓存路径 100% 保留无闪退。
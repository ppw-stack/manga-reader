# 展示素材目录（`docs/assets/`）

本目录存放 `README.md` 展示的 App 运行截图与动效演示素材。

> [!IMPORTANT]
> **版权合规红线（App Store Guideline 5.2）**：所有截图与录屏**只能使用内置原创零版权示例漫画**（《星穹回响》`echoes_vol4_demo.cbz` 与 `MangaReader/Resources/SampleCovers/`），严禁出现任何知名版权漫画画面。

## 采集方式

运行 [`scripts/capture-screenshots.sh`](../../scripts/capture-screenshots.sh) 会自动完成：

1. `xcodegen generate` 并卸载模拟器上的 App，保证从首次启动状态开始；
2. 用 `MangaReaderUITests/ScreenshotTests.swift` 点击「先体验 1 本内置示例漫画」，依次进入书架、阅读器与 HUD，iPad 旋转到横屏；
3. 用 `xcrun simctl io screenshot` 抓取画面，再用 `sips` 压缩到 README 展示尺寸。

## 现有素材

| 文件名 | 内容 | 来源 |
| :--- | :--- | :--- |
| `iphone-bookshelf.png` | iPhone 竖屏书架（含内置示例漫画） | iPhone 17 模拟器 |
| `iphone-reader.jpg` | iPhone 沉浸阅读器纯净画面 | iPhone 17 模拟器 |
| `iphone-reader-hud.jpg` | iPhone 阅读器深色 HUD | iPhone 17 模拟器 |
| `ipad-bookshelf.png` | iPad 大屏书架（含内置示例漫画） | iPad Pro 13-inch (M5) 模拟器 |
| `ipad-reader.jpg` | iPad 横屏跨页双页阅读 | iPad Pro 13-inch (M5) 模拟器 |
| `ipad-reader-hud.jpg` | iPad 横屏阅读器深色 HUD | iPad Pro 13-inch (M5) 模拟器 |

书库截图保留 PNG 以保证 UI 边缘清晰；阅读器画面以插画为主，转 JPEG 以控制仓库体积。

## 待真机补充

| 建议文件名 | 内容 |
| :--- | :--- |
| `demo-page-curl.gif` | 拟真卷页翻页动效 |
| `demo-ai-compare.gif` | Core ML 超分长按 A/B 原图对比 |

录屏建议：真机屏幕录制后用 `ffmpeg` 转 GIF，宽度 ≤ 360px、≤ 8 MB。模拟器无法如实呈现 Neural Engine 推理，AI 对比素材请以真机为准。

# 展示素材目录（`docs/assets/`）

本目录存放根目录 `README.md` 使用的 Taka 品牌横幅、社交预览图、App 运行截图与动效演示素材。

> [!IMPORTANT]
> **版权合规红线（App Store Guideline 5.2）**：所有截图与录屏**只能使用内置原创零版权示例漫画**（《星穹回响》`echoes_vol4_demo.cbz` 与 `MangaReader/Resources/SampleCovers/`），严禁出现任何知名版权漫画画面。

## 品牌素材与来源

品牌视觉来自 Taka 品牌交接包中的 **Google Flow 定稿原图**，不得替换为第三方漫画封面、角色或其他受版权保护的画面：

| 编号 | 定稿素材 | 仓库路径 / 派生用途 |
| :--- | :--- | :--- |
| A1 | Ink 墨黑折纸鹰 | `docs/brand/flow-raw/taka-icon-ink-hero.png` → 默认 `AppIcon` |
| A2 | Paper 和纸浅白折纸鹰 | `docs/brand/flow-raw/taka-icon-paper-hero.png` → `AppIconPaper` |
| A3 | Sapphire 深海玻璃蓝折纸鹰 | `docs/brand/flow-raw/taka-icon-sapphire-hero.png` → `AppIconSapphire` |
| B1 | Taka 16:9 品牌横幅 | `docs/assets/taka-readme-hero.png`（素材源，供脚本派生社交预览图）；README 展示用压缩版 `taka-readme-hero.jpg`（约 200 KB） |

### 重新生成 App 图标与社交预览图

在仓库根目录运行 [`scripts/generate-app-icons.py`](../../scripts/generate-app-icons.py)，需要 Python 3 与 Pillow：

```bash
python3 -m pip install Pillow
python3 scripts/generate-app-icons.py
```

脚本读取上述 A1 / A2 / A3 与 B1 定稿素材，生成三套 **1024×1024、无 Alpha 通道**的 iOS 图标、60×60 / 120×120 / 180×180（1× / 2× / 3×）设置页预览图及对应 `Contents.json`，并从 B1 派生 `docs/assets/taka-social-preview-1280x640.png`（GitHub Social Preview，1280×640）。三套主图标固定输出到：

- `MangaReader/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`（Ink，默认）
- `MangaReader/Resources/Assets.xcassets/AppIconPaper.appiconset/AppIconPaper.png`（Paper）
- `MangaReader/Resources/Assets.xcassets/AppIconSapphire.appiconset/AppIconSapphire.png`（Sapphire）

仅校验现有产物而不修改文件时，运行：

```bash
python3 scripts/generate-app-icons.py --check
```

更新视觉时请修改定稿原图并重新运行脚本，不要只手工替换派生图，以免 README、设置页预览与 App 图标不一致。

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

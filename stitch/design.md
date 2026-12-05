---
colors:
  primary: "#2F80ED"
  secondary: "#6C5CE7"
  tertiary: "#F59E0B"
  neutral: "#8E8E93"
  surface: "#121316"
  on-surface: "#F5F7FA"
  surface-elevated: "#1C1E24"
  border-subtle: "#2A2D36"
  error: "#EF4444"
typography:
  font-sans: "SF Pro Display, PingFang SC, Inter, sans-serif"
  font-mono: "SF Mono, JetBrains Mono, monospace"
  headline-lg: "28px / 700 / 1.25"
  headline-md: "20px / 600 / 1.35"
  body-md: "15px / 400 / 1.5"
  label-md: "13px / 500 / 1.4"
  label-sm: "11px / 500 / 1.3"
rounded:
  sm: "6px"
  md: "12px"
  lg: "18px"
  xl: "24px"
  full: "9999px"
---

> [!IMPORTANT]
> **归档说明（已取代）**：本文件记录的是早期 Google Stitch 探索阶段的「全深色炭黑画廊风」视觉草案，**已由 [docs/spec.md](../docs/spec.md) 第 3 章与 [stitch/README.md](README.md) 的定稿视觉规范取代**。
> 当前正式视觉基调为分层方案：**浅色主界面**（书架 / 远程书库 / 详情 / 设置：`#F2F2F7` 画布、`#FFFFFF` 卡片、`#007AFF` 主色）+ **深色阅读器 HUD**（`#000000` OLED 纯黑画布、`rgba(28, 30, 36, 0.85)` 毛玻璃浮层、`#7C3AED` AI 超分强调色）。新增 UI 与视觉迭代请一律以 `docs/spec.md` 第 3 章与 `MangaReader/DesignSystem/ThemeTokens.swift` 为准。

## Overview
A completely free, ad-free, native iOS & iPadOS local/NAS comic and manga reader ("Form A"). Visual mood: "Gallery-grade dark minimalism"—the interface stays whisper-quiet so comic artwork and vibrant covers take center stage. Avoid cluttered engineer-style settings screens, paywalls, or promotional banners; favor generous whitespace, translucent glass overlays, and crisp iOS Human Interface Guidelines ergonomics.

## Colors
- **Main Canvas (`#121316`)**: Deep charcoal-black for bookshelf, remote source browsing, and settings to reduce eye fatigue during night reading.
- **Reader Background (`#000000`)**: Pure OLED black behind comic pages for maximum contrast and battery efficiency.
- **Elevated Surface (`#1C1E24`)**: Cards, bottom sheets, storage breakdown bars, and NAS connection tiles with subtle `1px solid #2A2D36` borders.
- **Primary Accent (`#2F80ED`)**: Active reading progress bars, primary CTAs, and active tab icons.
- **AI Accent (`#6C5CE7`)**: Reserved exclusively for on-device AI Super-Resolution / Denoise toggles and badges (local Core ML processing, zero cloud cost).
- **Text Hierarchy**: Primary `#F5F7FA`, Secondary `#9CA3AF`, Muted `#6B7280`.

## Typography
- Clean sans-serif hierarchy optimized for mixed Chinese, Japanese, and English manga titles.
- Book titles on shelf cards and detail headers MUST allow up to 2 full lines of wrapping (never truncate the middle of long Chinese filenames).
- Use tabular numerals (`font-variant-numeric: tabular-nums`) for page counters (e.g., `42 / 186`), file sizes (`142 MB`), storage bars, and reading progress percentages.

## Layout
- Base spacing unit: `4px` (`8 / 12 / 16 / 20 / 24px` scale).
- iPhone mobile viewport (`393x852px`) with `16px` horizontal screen padding.
- Bookshelf uses a 3-column cover grid (`2:3` aspect ratio) with `12px` gutters.
- Bottom navigation uses a floating translucent iOS tab bar with 3 tabs: `书架` (Library), `远程书库` (Sources), and `设置` (Settings & Storage).

## Elevation & Depth
- Reader top/bottom HUDs and floating control sheets use frosted translucent surfaces (`rgba(28, 30, 36, 0.85)` with `20px` backdrop blur) rather than heavy drop shadows.
- Book covers feature subtle `1px` inner highlight borders so dark covers remain clearly distinguishable against the `#121316` canvas.

## Shapes
- Comic book covers: `8px` radius.
- Connection cards, storage overview cards, and grouped settings lists: `14px` radius.
- Bottom sheets & modals: `24px` top corner radius with a centered drag handle (`36x4px`).
- Filter chips & status badges ("CBZ 流式", "RTL 自动", "AI 画质"): `full` pill radius.

## Components
- **Cover Card**: 2:3 cover thumbnail, subtle bottom-edge progress bar (`3px` height, `#2F80ED`), top-right compact format/cloud pill, 2-line full title below + muted subtitle (`第 4 卷 · 68%`).
- **Reader Bottom HUD**: Reversible RTL/LTR seekbar with live page badge and compact thumbnail strip; quick icon bar for Reading Mode (Single / Double-Page Spread / Webtoon Seamless), Auto Crop Borders, On-Device AI Enhance, Auto-Scroll, and More Settings.
- **Source Row**: Leading protocol icon (SMB, WebDAV, Komga/OPDS, iCloud, Aliyun Drive, Baidu Netdisk), server name, online status dot, streaming capability tag, and chevron.
- **Storage Breakdown Card**: Horizontal stacked bar visualizing local comics, streaming/CBR extraction cache, and cover thumbnails, paired with a one-tap cache cleanup button.

## Do's and Don'ts
- **Do**: Keep reader controls completely hidden by default and neatly grouped into a clean translucent bottom sheet when tapped.
- **Do**: Surface clear one-tap toggles for Japanese RTL direction, +1/-1 double-page cover offset, screentone-preserving on-device AI denoise, and iOS native Live Text selection/translation.
- **Don't**: Include paywalls, subscription upsells, locked feature badges, or ad banners anywhere in the interface.
- **Don't**: Crowd screens with dense technical checkboxes or raw URL paths on the main bookshelf.

# Third-Party Notices

MangaReader 的**源代码**采用 [Apache License 2.0](LICENSE)。本文件列出随项目使用或分发的第三方组件及其许可证；这些组件**不受** Apache-2.0 覆盖。

---

## 1. AMSMB2 — LGPL-2.1

- 项目：https://github.com/amosavian/AMSMB2
- 许可证：GNU Lesser General Public License v2.1
- 全文：[LICENSES/LGPL-2.1.txt](LICENSES/LGPL-2.1.txt)
- 说明：通过 Swift Package Manager 静态链接。分发二进制（IPA）时需遵守 LGPL-2.1 第 6 条：提供对应源代码，并允许用户替换/重新链接该库。源码已在本仓库与上游公开；如需替换该库，请修改 `Package.swift` 后重新构建。

## 2. Unrar.swift — MIT

- 项目：https://github.com/mtgto/Unrar.swift
- 许可证：MIT
- Copyright (c) 2021 mtgto
- 全文：[LICENSES/MIT-Unrar.swift.txt](LICENSES/MIT-Unrar.swift.txt)

## 3. UnRAR — freeware

- 版权：Alexander Roshal
- 许可证：UnRAR freeware license（source-available，非 OSI 开源）
- 全文：[LICENSES/UnRAR.txt](LICENSES/UnRAR.txt)

UnRAR 许可证要求随分发保留以下段落：

> 2. UnRAR source code may be used in any software to handle RAR archives without limitations free of charge, but cannot be used to develop RAR (WinRAR) compatible archiver and to re-create RAR compression algorithm, which is proprietary. Distribution of modified UnRAR source code in separate form or as a part of other software is permitted, provided that full text of this paragraph, starting from "UnRAR source code" words, is included in license, or in documentation if license is not available, and in source code comments of resulting package.

本项目仅使用 UnRAR 解压 RAR/CBR 归档，不实现 RAR 压缩器，符合上述许可。

## 4. Core ML 模型权重 — 独立许可证

模型权重**不随本仓库分发**，由 App 在运行时从 Hugging Face 下载：

- https://huggingface.co/22ppw/manga-reader-coreml-models

**这些权重不适用本项目的 Apache-2.0 许可证。** 各上游模型的授权需单独遵守：

| 模型 | 上游 / 授权说明 |
|---|---|
| MangaJaNai V1 | https://github.com/the-database/MangaJaNai ；仓库 `LICENSE` 为 **CC BY-NC 4.0（非商业，无 SA）** |
| IllustrationJaNai V3 | OpenModelDB 标注为 **CC BY-NC-SA 4.0（非商业）**：https://openmodeldb.info/models/4x-IllustrationJaNai-V1-ESRGAN （V3-detail 变体建议再向上游作者确认） |
| Waifu2x 系列 | https://github.com/nagadomi/nunif ；仓库与权重随附 **MIT**，商用前建议确认 |

> 如果你要商用、或要重新分发模型权重，请先向上游确认授权，并保留署名。Hugging Face 模型仓库已更新为 `license: other` + 逐模型授权表 + `LICENSES/` 全文：https://huggingface.co/22ppw/manga-reader-coreml-models

## 5. 项目自带素材

- `MangaReader/Resources/SampleCovers/` 下的示例封面与 `echoes_vol4_demo.cbz` 是为本项目制作的原创示例素材，随代码以 Apache-2.0 提供。
- `stitch/` 下的原型与截图由 Google Stitch 生成；如需商用，请自行确认 Google 对生成内容的使用条款。
- App 图标与设计稿如使用了第三方素材，请在此补充来源与授权。

## 6. Apple 系统框架

App 使用 SwiftUI、SwiftData、Core ML、VisionKit、Network.framework 等 Apple 系统框架。这些框架不随本仓库分发，适用 Apple 的 SDK 许可协议。

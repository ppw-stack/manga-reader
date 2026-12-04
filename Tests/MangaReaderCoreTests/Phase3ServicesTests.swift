import XCTest
import CoreGraphics
@testable import MangaReaderCore

final class Phase3ServicesTests: XCTestCase {

    // MARK: - 1. 512×512 分块 + Overlap Padding 规划与无缝覆盖 (SPEC §7.5)

    func testTileGridPlannerCoversImageWithoutGaps() {
        let tiles = TileGridPlanner.planTiles(imageWidth: 1200, imageHeight: 1600, tileSize: 512, overlap: 16)
        // 宽 1200 -> 3 列 (512, 512, 176)；高 1600 -> 4 行 (512, 512, 512, 64) => 共 12 块
        XCTAssertEqual(tiles.count, 12)

        let coveredArea = tiles.reduce(0) { $0 + Int($1.validSourceRect.width * $1.validSourceRect.height) }
        XCTAssertEqual(coveredArea, 1200 * 1600)

        // 中间块必须同时带有四边 Overlap Padding
        let centerTile = tiles[4] // row 1, col 1 -> valid origin (512, 512)
        XCTAssertEqual(centerTile.validSourceRect.origin, CGPoint(x: 512, y: 512))
        XCTAssertEqual(centerTile.paddedSourceRect.origin, CGPoint(x: 496, y: 496))
        XCTAssertEqual(centerTile.innerValidRect.origin, CGPoint(x: 16, y: 16))
    }

    // MARK: - 2. 端侧分块超分：1× 保网点增强 vs 2× 超分放大

    func testSuperResolutionPipeline1xAnd2x() async throws {
        let width = 300
        let height = 400
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 60, y: 80, width: 180, height: 240))
        let source = try XCTUnwrap(ctx.makeImage())

        let pipeline = SuperResolutionPipeline()

        // 保网点模式（1× 增强不放大）
        let enhanced1x = await pipeline.enhance(image: source, strength: .standard, preserveScreentone: true, tileSize: 200, overlap: 16)
        XCTAssertEqual(enhanced1x.width, width)
        XCTAssertEqual(enhanced1x.height, height)

        // 关闭保网点（2× 超分放大）
        let enhanced2x = await pipeline.enhance(image: source, strength: .strong, preserveScreentone: false, tileSize: 200, overlap: 16)
        XCTAssertEqual(enhanced2x.width, width * 2)
        XCTAssertEqual(enhanced2x.height, height * 2)
    }

    // MARK: - 3. 蓝牙手柄 / 键盘映射（RTL vs LTR + 自定义改键）

    func testReaderInputControllerBindings() {
        let rtlController = ReaderInputController(bindings: ReaderInputController.defaultBindings(for: .rtl))
        XCTAssertEqual(rtlController.resolveAction(for: .arrowLeft), .nextPage)
        XCTAssertEqual(rtlController.resolveAction(for: .arrowRight), .previousPage)
        XCTAssertEqual(rtlController.resolveAction(for: .gamepadR1), .nextPage)

        let ltrController = ReaderInputController(bindings: ReaderInputController.defaultBindings(for: .ltr))
        XCTAssertEqual(ltrController.resolveAction(for: .arrowLeft), .previousPage)
        XCTAssertEqual(ltrController.resolveAction(for: .arrowRight), .nextPage)

        ltrController.bind(.gamepadButtonY, to: .toggleHUD)
        XCTAssertEqual(ltrController.resolveAction(for: .gamepadButtonY), .toggleHUD)
    }

    // MARK: - 5. 3×3 九宫格翻页热区解析 (Sprint 1)

    func testTapZoneResolverPresets() {
        // 中央区域始终呼出 HUD
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.5, y: 0.5), preset: .rightHandedRTL, direction: .rtl), .toggleHUD)
        // 日漫右翻：左侧为下一页，右侧为上一页
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.15, y: 0.5), preset: .rightHandedRTL, direction: .rtl), .nextPage)
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.85, y: 0.5), preset: .rightHandedRTL, direction: .rtl), .previousPage)
        // 美漫左翻：右侧为下一页，左侧为上一页
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.85, y: 0.5), preset: .leftHandedLTR, direction: .ltr), .nextPage)
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.15, y: 0.5), preset: .leftHandedLTR, direction: .ltr), .previousPage)
        // 条漫热区：下方下一页，上方上一页
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.5, y: 0.9), preset: .verticalWebtoon, direction: .webtoon), .nextPage)
        XCTAssertEqual(TapZoneResolver.resolve(normalizedPoint: CGPoint(x: 0.5, y: 0.1), preset: .verticalWebtoon, direction: .webtoon), .previousPage)
    }

    // MARK: - 6. 在线 AI 模型目录与 MLMultiArray RGB 往返转换

    func testAIModelPresetURLsZipExtractionAndMultiArrayRoundTrip() throws {
        let preset = try XCTUnwrap(AIModelPreset.catalog.first)
        XCTAssertEqual(
            preset.downloadURL(mirror: .hfMirror)?.absoluteString,
            "https://hf-mirror.com/22ppw/manga-reader-coreml-models/resolve/main/MangaJaNai-V1-2x-1600p.mlpackage.zip"
        )
        XCTAssertEqual(
            preset.downloadURL(mirror: .huggingFace)?.absoluteString,
            "https://huggingface.co/22ppw/manga-reader-coreml-models/resolve/main/MangaJaNai-V1-2x-1600p.mlpackage.zip"
        )

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ai_zip_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let zipURL = tempRoot.appendingPathComponent("sample.mlpackage.zip")
        try ZipArchiveWriter.writeStoreArchive(
            entries: [
                ZipArchiveWriter.InputEntry(name: "Sample.mlpackage/Manifest.json", data: Data("{\"itemInfoEntries\":{}}".utf8))
            ],
            to: zipURL
        )
        let extractDir = tempRoot.appendingPathComponent("extracted")
        try ModelDownloadManager.extractZipArchive(at: zipURL, to: extractDir)
        let located = ModelDownloadManager.locateModelArtifact(in: extractDir)
        XCTAssertEqual(located?.lastPathComponent, "Sample.mlpackage")

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let src = try XCTUnwrap(ctx.makeImage())

        let array = try XCTUnwrap(
            SuperResolutionPipeline.makeNCHWMultiArray(from: src, width: 16, height: 16, dataType: .float32)
        )
        XCTAssertEqual(array.shape.map(\.intValue), [1, 3, 16, 16])
        XCTAssertEqual(array[[0, 0, 8, 8] as [NSNumber]].floatValue, 0.4, accuracy: 0.02)
        XCTAssertEqual(array[[0, 1, 8, 8] as [NSNumber]].floatValue, 0.6, accuracy: 0.02)
        XCTAssertEqual(array[[0, 2, 8, 8] as [NSNumber]].floatValue, 0.8, accuracy: 0.02)
        let restored = try XCTUnwrap(SuperResolutionPipeline.makeCGImage(fromNCHW: array))
        XCTAssertEqual(restored.width, 16)
        XCTAssertEqual(restored.height, 16)
    }
}

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MangaReaderCore

final class OfflineSuperResolutionTests: XCTestCase {

    private func makeTestPNGData(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 255, count: height * bytesPerRow)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = r
            rgba[i + 1] = g
            rgba[i + 2] = b
            rgba[i + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            throw XCTSkip("Unable to create synthetic CGImage")
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw XCTSkip("Unable to create PNG destination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func testStreamingZipArchiveWriterProducesValidReadableCBZ() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("streaming_zip_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cbzURL = tempDir.appendingPathComponent("sample.cbz")
        let p1 = try makeTestPNGData(width: 48, height: 64, r: 220, g: 120, b: 80)
        let p2 = try makeTestPNGData(width: 48, height: 64, r: 60, g: 150, b: 210)
        let xml = Data("<ComicInfo><Title>Test Manga</Title></ComicInfo>".utf8)

        let writer = try StreamingZipArchiveWriter(destinationURL: cbzURL)
        try writer.appendEntry(name: "ComicInfo.xml", data: xml)
        try writer.appendEntry(name: "page_0001.png", data: p1)
        try writer.appendEntry(name: "page_0002.png", data: p2)
        try writer.finalize()

        let reader = try ZipArchiveReader(url: cbzURL)
        XCTAssertEqual(reader.pageCount, 2)
        XCTAssertEqual(try reader.readImageData(at: 0), p1)
        XCTAssertEqual(try reader.readImageData(at: 1), p2)
        XCTAssertEqual(try reader.readComicInfoData(), xml)
    }

    func testOfflineSuperResolutionConvertsCBZAtomicallyAndWritesMarker() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("offline_sr_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cbzURL = tempDir.appendingPathComponent("vol1.cbz")
        let p1 = try makeTestPNGData(width: 64, height: 80, r: 200, g: 180, b: 160)
        let p2 = try makeTestPNGData(width: 64, height: 80, r: 100, g: 140, b: 200)
        let xml = Data("<ComicInfo><Title>Offline SR Demo</Title></ComicInfo>".utf8)

        try ZipArchiveWriter.writeStoreArchive(
            entries: [
                .init(name: "ComicInfo.xml", data: xml),
                .init(name: "01.png", data: p1),
                .init(name: "02.png", data: p2)
            ],
            to: cbzURL
        )

        XCTAssertFalse(OfflineSuperResolutionService.isOfflineUpscaled(at: cbzURL))

        // 使用纯 Core Image 管线（无外部 Core ML 权重）确保在任意测试环境稳定验证 2× 放大与流式落盘
        let pipeline = SuperResolutionPipeline(compiledModelURL: tempDir.appendingPathComponent("nonexistent.mlmodelc"))
        let service = OfflineSuperResolutionService()

        let result = try await service.convertSingleFile(
            at: cbzURL,
            strength: .standard,
            preserveScreentone: false,
            outputFormat: .heic,
            compressionQuality: 0.88,
            modelID: "TestModel-v1",
            modelDisplayName: "测试超分模型",
            tempDirectory: tempDir,
            pipeline: pipeline
        )

        XCTAssertEqual(result.outputURL.path, cbzURL.path)
        XCTAssertEqual(result.pageCount, 2)
        XCTAssertTrue(OfflineSuperResolutionService.isOfflineUpscaled(at: cbzURL))

        let marker = try XCTUnwrap(OfflineSuperResolutionService.readUpscaleMarker(at: cbzURL))
        XCTAssertEqual(marker.modelID, "TestModel-v1")
        XCTAssertEqual(marker.modelDisplayName, "测试超分模型")
        XCTAssertEqual(marker.strength, .standard)
        XCTAssertFalse(marker.preserveScreentone)

        let reader = try ZipArchiveReader(url: cbzURL)
        XCTAssertEqual(reader.pageCount, 2)
        XCTAssertEqual(try reader.readComicInfoData(), xml)

        // 验证输出分辨率已 2× 放大（64×80 -> 128×160）
        let page0Data = try reader.readImageData(at: 0)
        let decoded = try XCTUnwrap(ImageIODecoder.downsample(data: page0Data, maxPixelSize: 4096))
        XCTAssertEqual(decoded.width, 128)
        XCTAssertEqual(decoded.height, 160)
    }

    func testOfflineSuperResolutionCancellationPreservesOriginalFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("offline_sr_cancel_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cbzURL = tempDir.appendingPathComponent("cancel_me.cbz")
        let p1 = try makeTestPNGData(width: 64, height: 64, r: 90, g: 90, b: 90)
        try ZipArchiveWriter.writeStoreArchive(
            entries: [.init(name: "01.png", data: p1)],
            to: cbzURL
        )
        let originalBytes = try Data(contentsOf: cbzURL)

        let service = OfflineSuperResolutionService()
        let pipeline = SuperResolutionPipeline(compiledModelURL: tempDir.appendingPathComponent("nonexistent.mlmodelc"))

        let task = Task {
            try await service.convertSingleFile(
                at: cbzURL,
                strength: .light,
                preserveScreentone: true,
                outputFormat: .jpeg,
                tempDirectory: tempDir,
                pipeline: pipeline
            )
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation error")
        } catch {
            // Cancelled as expected
        }

        // 确认原文件毫发无损，且无残留 .cbz.part 临时文件
        XCTAssertEqual(try Data(contentsOf: cbzURL), originalBytes)
        XCTAssertFalse(OfflineSuperResolutionService.isOfflineUpscaled(at: cbzURL))
        let leftovers = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "part" }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testCoreMLStrengthBlendProducesExpectedAlphaMix() throws {
        XCTAssertEqual(SuperResolutionPipeline.coreMLBlendAlpha(for: .light), 0.45, accuracy: 0.001)
        XCTAssertEqual(SuperResolutionPipeline.coreMLBlendAlpha(for: .standard), 0.75, accuracy: 0.001)
        XCTAssertEqual(SuperResolutionPipeline.coreMLBlendAlpha(for: .strong), 1.0, accuracy: 0.001)

        let origData = try makeTestPNGData(width: 8, height: 8, r: 0, g: 0, b: 0)
        let enhData = try makeTestPNGData(width: 16, height: 16, r: 200, g: 100, b: 0)
        let orig = try XCTUnwrap(ImageIODecoder.downsample(data: origData, maxPixelSize: 64))
        let enh = try XCTUnwrap(ImageIODecoder.downsample(data: enhData, maxPixelSize: 64))

        func sampleFirstPixelRGB(_ img: CGImage) -> (Int, Int, Int) {
            var pixel = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
        }

        let lightOut = SuperResolutionPipeline.blend(enhanced: enh, withOriginal: orig, alpha: 0.45)
        XCTAssertEqual(lightOut.width, 16)
        XCTAssertEqual(lightOut.height, 16)
        let (lr, lg, _) = sampleFirstPixelRGB(lightOut)
        XCTAssertEqual(lr, 90, accuracy: 4)
        XCTAssertEqual(lg, 45, accuracy: 4)

        let stdOut = SuperResolutionPipeline.blend(enhanced: enh, withOriginal: orig, alpha: 0.75)
        let (sr, sg, _) = sampleFirstPixelRGB(stdOut)
        XCTAssertEqual(sr, 150, accuracy: 4)
        XCTAssertEqual(sg, 75, accuracy: 4)

        let strongOut = SuperResolutionPipeline.blend(enhanced: enh, withOriginal: orig, alpha: 1.0)
        let (strR, strG, _) = sampleFirstPixelRGB(strongOut)
        XCTAssertEqual(strR, 200, accuracy: 2)
        XCTAssertEqual(strG, 100, accuracy: 2)
    }

    func testPageColorClassifierDistinguishesGrayscaleYellowedScanAndColor() throws {
        // 1. 纯黑白漫画页 -> grayscale
        let bwData = try makeTestPNGData(width: 64, height: 64, r: 128, g: 128, b: 128)
        let bwImg = try XCTUnwrap(ImageIODecoder.downsample(data: bwData, maxPixelSize: 64))
        XCTAssertEqual(PageColorClassifier.classify(bwImg), .grayscale)

        // 2. 轻度泛黄老扫图（R=242, G=236, B=227, chroma=15 <= 18）-> grayscale
        let scanData = try makeTestPNGData(width: 64, height: 64, r: 242, g: 236, b: 227)
        let scanImg = try XCTUnwrap(ImageIODecoder.downsample(data: scanData, maxPixelSize: 64))
        XCTAssertEqual(PageColorClassifier.classify(scanImg), .grayscale)

        // 3. 彩色插页 -> color
        let colorData = try makeTestPNGData(width: 64, height: 64, r: 220, g: 80, b: 140)
        let colorImg = try XCTUnwrap(ImageIODecoder.downsample(data: colorData, maxPixelSize: 64))
        XCTAssertEqual(PageColorClassifier.classify(colorImg), .color)
    }

    func testNewOnlineModelCatalogCoversBWAndColorWithHuggingFaceMirror() {
        let catalog = AIModelPreset.catalog
        XCTAssertEqual(catalog.count, 6)
        XCTAssertTrue(catalog.contains(where: { $0.id == "MangaJaNai-V1-2x-1600p" && $0.category == .bwManga }))
        XCTAssertTrue(catalog.contains(where: { $0.id == "IllustrationJaNai-V3-2x-FDAT-M" && $0.category == .colorIllustration }))
        XCTAssertTrue(catalog.contains(where: { $0.id == "Waifu2x-SwinUNet-ArtScan-4x" && $0.category == .bwManga }))
        XCTAssertTrue(catalog.contains(where: { $0.id == "Waifu2x-SwinUNet-Art-2x" && $0.category == .colorIllustration }))
        for preset in catalog {
            XCTAssertEqual(preset.repoPath, "22ppw/manga-reader-coreml-models")
            XCTAssertEqual(
                preset.downloadURL(mirror: .hfMirror)?.absoluteString,
                "https://hf-mirror.com/22ppw/manga-reader-coreml-models/resolve/main/\(preset.fileName)"
            )
        }
    }
}

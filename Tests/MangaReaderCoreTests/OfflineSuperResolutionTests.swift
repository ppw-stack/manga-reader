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
}

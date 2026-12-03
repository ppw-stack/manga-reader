import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MangaReaderCore

final class MangaReaderCoreTests: XCTestCase {

    // MARK: - 1. 魔数嗅探 + 垃圾过滤 + 自然排序 (SPEC §7.3)

    func testMagicByteSniffing() {
        XCTAssertEqual(ArchiveEntryFilter.sniffFormat(data: Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])), .zip)
        XCTAssertEqual(ArchiveEntryFilter.sniffFormat(data: Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])), .rar)
        XCTAssertEqual(ArchiveEntryFilter.sniffFormat(data: Data("%PDF-1.7".utf8)), .pdf)
        XCTAssertEqual(ArchiveEntryFilter.sniffFormat(data: Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])), .sevenZip)
        XCTAssertEqual(ArchiveEntryFilter.sniffFormat(data: Data("hello".utf8)), .unknown)
    }

    func testJunkFilteringAndNaturalSort() {
        let rawEntries = [
            "__MACOSX/._01.jpg",
            "folder/._02.jpg",
            "folder/.DS_Store",
            "folder/Thumbs.db",
            "vol1/page10.jpg",
            "vol1/page2.jpg",
            "vol1/page1.jpg",
            "vol1/ComicInfo.xml"
        ]
        let images = ArchiveEntryFilter.naturalSort(rawEntries.filter { ArchiveEntryFilter.isImageEntry($0) })
        XCTAssertEqual(images, ["vol1/page1.jpg", "vol1/page2.jpg", "vol1/page10.jpg"])
        XCTAssertTrue(ArchiveEntryFilter.isComicInfoXML("vol1/ComicInfo.xml"))
    }

    // MARK: - 2. ComicInfo.xml 解析 (SPEC §7.3)

    func testComicInfoXMLParserDetectsRTL() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <ComicInfo>
          <Series>星穹回响</Series>
          <Title>第 4 卷 · 苍穹之翼</Title>
          <Number>4</Number>
          <Writer>林野航</Writer>
          <Summary>近地轨道空间站的异常脉冲信号。</Summary>
          <Genre>科幻, 冒险、硬核太空</Genre>
          <PageCount>186</PageCount>
          <Manga>YesAndRightToLeft</Manga>
        </ComicInfo>
        """
        let meta = ComicInfoParser.parse(data: Data(xml.utf8))
        XCTAssertNotNil(meta)
        XCTAssertEqual(meta?.series, "星穹回响")
        XCTAssertEqual(meta?.title, "第 4 卷 · 苍穹之翼")
        XCTAssertEqual(meta?.number, 4)
        XCTAssertEqual(meta?.writer, "林野航")
        XCTAssertEqual(meta?.genres, ["科幻", "冒险", "硬核太空"])
        XCTAssertEqual(meta?.pageCount, 186)
        XCTAssertEqual(meta?.inferredReadingDirection, .rtl)
        XCTAssertTrue(meta?.isAutoDetectedRTL == true)
    }

    // MARK: - 3. ZIP / CBZ Central Directory 随机访问读取 (SPEC §2.1 & §7.3)

    func testZipArchiveReaderWithRealCBZ() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let macosxDir = srcDir.appendingPathComponent("__MACOSX", isDirectory: true)
        try FileManager.default.createDirectory(at: macosxDir, withIntermediateDirectories: true)

        let pngData1 = try makeSolidPNG(width: 200, height: 300)
        let pngData2 = try makeSolidPNG(width: 400, height: 300) // wide spread
        try pngData1.write(to: srcDir.appendingPathComponent("page2.png"))
        try pngData2.write(to: srcDir.appendingPathComponent("page10.png"))
        try pngData1.write(to: macosxDir.appendingPathComponent("._page2.png"))
        try Data("<ComicInfo><Series>测试作品</Series><Manga>YesAndRightToLeft</Manga></ComicInfo>".utf8)
            .write(to: srcDir.appendingPathComponent("ComicInfo.xml"))

        let cbzURL = tempDir.appendingPathComponent("test.cbz")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = srcDir
        proc.arguments = ["-r", "-q", cbzURL.path, "."]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        XCTAssertEqual(try ArchiveEntryFilter.sniffFormat(at: cbzURL), .zip)

        let reader = try ZipArchiveReader(url: cbzURL)
        XCTAssertEqual(reader.pageCount, 2)
        XCTAssertTrue(reader.imageEntries[0].path.hasSuffix("page2.png"))
        XCTAssertTrue(reader.imageEntries[1].path.hasSuffix("page10.png"))

        let xmlData = try XCTUnwrap(try reader.readComicInfoData())
        let meta = try XCTUnwrap(ComicInfoParser.parse(data: xmlData))
        XCTAssertEqual(meta.series, "测试作品")
        XCTAssertTrue(meta.isAutoDetectedRTL)

        let extractedPage2 = try reader.readImageData(at: 1)
        let dims = try XCTUnwrap(ImageIODecoder.readPixelDimensions(from: extractedPage2))
        XCTAssertEqual(dims, ImagePixelDimensions(width: 400, height: 300))
        XCTAssertTrue(dims.isWideSpread)
    }

    // MARK: - 4. ImageIO 下采样 + 条漫 2048px 切片 + [-1, +3] 预加载窗口 (SPEC §7.1 & §7.2)

    func testImageIODownsampleAndWebtoonSlicing() throws {
        let tallPNG = try makeSolidPNG(width: 800, height: 5000)
        let dims = try XCTUnwrap(ImageIODecoder.readPixelDimensions(from: tallPNG))
        XCTAssertTrue(dims.requiresWebtoonSlicing(threshold: 4096))

        let downsampled = try XCTUnwrap(ImageIODecoder.downsample(data: tallPNG, maxPixelSize: 1000))
        XCTAssertLessThanOrEqual(max(downsampled.width, downsampled.height), 1000)

        let fullCG = try XCTUnwrap(ImageIODecoder.downsample(data: tallPNG, maxPixelSize: 5000))
        let sliceDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sliceDir) }

        let slices = try WebtoonTileSlicer.sliceIfNeeded(image: fullCG, tileHeight: 2048, outputDirectory: sliceDir)
        XCTAssertEqual(slices.count, 3)
        XCTAssertEqual(slices.map(\.height), [2048, 2048, 904])

        XCTAssertEqual(PagePreloadCache.preloadIndices(around: 5, totalPages: 20), [4, 5, 6, 7, 8])
        XCTAssertEqual(PagePreloadCache.preloadIndices(around: 0, totalPages: 3), [0, 1, 2])
    }

    // MARK: - 5. 存储空间统计与一键清理 (SPEC §5.2)

    func testStorageManagerAccountingAndCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = StorageManager(rootDirectory: root)
        try Data(repeating: 1, count: 4096).write(to: manager.localComicsDirectory.appendingPathComponent("a.cbz"))
        try Data(repeating: 2, count: 2048).write(to: manager.tempCacheDirectory.appendingPathComponent("tmp.bin"))
        try Data(repeating: 3, count: 1024).write(to: manager.thumbnailsDirectory.appendingPathComponent("thumb.jpg"))

        let before = manager.calculateBreakdown()
        XCTAssertEqual(before.localComicsBytes, 4096)
        XCTAssertEqual(before.tempCacheBytes, 2048)
        XCTAssertEqual(before.thumbnailsBytes, 1024)
        XCTAssertEqual(before.totalBytes, 7168)

        let freed = try manager.clearTemporaryCache()
        XCTAssertEqual(freed, 2048)
        XCTAssertEqual(manager.calculateBreakdown().tempCacheBytes, 0)
        XCTAssertEqual(manager.calculateBreakdown().localComicsBytes, 4096)
    }

    // MARK: - 6. 双向进度同步防回退 + AI 动态角标 (SPEC §7.4 & §5.2)

    func testProgressSyncAntiRegressionAndAIBadge() {
        let vol = ComicVolume(title: "第 1 卷", volumeNumber: 1, totalPages: 186, currentPage: 186, isRead: true)
        vol.mergeProgress(remotePage: 42, remoteIsRead: false)
        XCTAssertTrue(vol.isRead)
        XCTAssertEqual(vol.currentPage, 186)

        let suiteName = "com.mangareader.tests.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let settings = ReaderSettings(defaults: isolatedDefaults)
        XCTAssertNil(settings.aiOverlayBadgeText)
        settings.aiSuperResEnabled = true
        settings.preserveScreentone = true
        XCTAssertEqual(settings.aiOverlayBadgeText, "REAL-CUGAN 1× 增强")
        settings.preserveScreentone = false
        XCTAssertEqual(settings.aiOverlayBadgeText, "REAL-CUGAN 2× 超分")
    }

    // MARK: - Helper

    private func makeSolidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage() else {
            throw NSError(domain: "Test", code: 1)
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Test", code: 2)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}

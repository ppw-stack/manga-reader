import XCTest
import SwiftData
@testable import MangaReaderCore

final class RemoteLibraryScannerTests: XCTestCase {

    // MARK: - 1. 目录归并规则 + 自然排序 + 垃圾过滤

    func testSeriesGroupingFromNestedAndRootFiles() {
        let files: [ScannedRemoteComicFile] = [
            .init(urlString: "smb://nas/Comics/星穹回响/Vol.10.cbz", fileName: "Vol.10.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 120_000_000),
            .init(urlString: "smb://nas/Comics/星穹回响/Vol.2.cbz", fileName: "Vol.2.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 110_000_000),
            .init(urlString: "smb://nas/Comics/星穹回响/._Vol.2.cbz", fileName: "._Vol.2.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 4096),
            .init(urlString: "smb://nas/Comics/风栖列车时刻表.pdf", fileName: "风栖列车时刻表.pdf", parentFolderName: nil, fileFormat: "PDF", fileSizeBytes: 95_000_000),
            .init(urlString: "smb://nas/Comics/readme.txt", fileName: "readme.txt", parentFolderName: nil, fileFormat: "TXT", fileSizeBytes: 100)
        ]

        let grouped = RemoteScanGrouping.group(files: files)
        XCTAssertEqual(grouped.count, 2)

        let star = try? XCTUnwrap(grouped.first(where: { $0.seriesTitle == "星穹回响" }))
        XCTAssertEqual(star?.files.map(\.fileName), ["Vol.2.cbz", "Vol.10.cbz"])

        let train = try? XCTUnwrap(grouped.first(where: { $0.seriesTitle == "风栖列车时刻表" }))
        XCTAssertEqual(train?.files.count, 1)
        XCTAssertEqual(train?.files.first?.fileFormat, "PDF")
    }

    // MARK: - 2. 增量扫描去重 + 严格保留已有阅读进度与书签

    @MainActor
    func testIncrementalScanPreservesReadingProgress() throws {
        let schema = Schema([ComicSeries.self, ComicVolume.self, RemoteSource.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext

        let sourceID = UUID()
        let folderURL = "smb://192.168.1.50/Comics"
        let scanner = RemoteLibraryScanner()

        let batch1: [ScannedRemoteComicFile] = [
            .init(urlString: "\(folderURL)/星穹回响/Vol.01.cbz", fileName: "Vol.01.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 100_000),
            .init(urlString: "\(folderURL)/星穹回响/Vol.02.cbz", fileName: "Vol.02.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 110_000)
        ]

        let r1 = scanner.upsertIntoBookshelf(
            files: batch1,
            sourceID: sourceID,
            sourceName: "家庭 NAS",
            protocolType: .smb,
            folderURL: folderURL,
            context: context
        )
        XCTAssertEqual(r1.addedSeries, 1)
        XCTAssertEqual(r1.addedVolumes, 2)

        // 模拟用户阅读了 Vol.01 到第 42 页并打了书签
        let allSeries = try context.fetch(FetchDescriptor<ComicSeries>())
        XCTAssertEqual(allSeries.count, 1)
        let vol1 = try XCTUnwrap(allSeries[0].sortedVolumes.first)
        vol1.totalPages = 180
        vol1.currentPage = 42
        vol1.bookmarkedPages = [42]
        try context.save()

        // 二次增量扫描：包含已有 2 卷 + 新增 1 卷
        let batch2 = batch1 + [
            .init(urlString: "\(folderURL)/星穹回响/Vol.03.cbz", fileName: "Vol.03.cbz", parentFolderName: "星穹回响", fileFormat: "CBZ", fileSizeBytes: 120_000)
        ]
        let r2 = scanner.upsertIntoBookshelf(
            files: batch2,
            sourceID: sourceID,
            sourceName: "家庭 NAS",
            protocolType: .smb,
            folderURL: folderURL,
            context: context
        )
        XCTAssertEqual(r2.addedSeries, 0)
        XCTAssertEqual(r2.addedVolumes, 1)

        let updatedSeries = try context.fetch(FetchDescriptor<ComicSeries>())
        XCTAssertEqual(updatedSeries.count, 1)
        XCTAssertEqual(updatedSeries[0].volumes.count, 3)

        let checkedVol1 = try XCTUnwrap(updatedSeries[0].volumes.first(where: { $0.remotePath == "\(folderURL)/星穹回响/Vol.01.cbz" }))
        XCTAssertEqual(checkedVol1.currentPage, 42)
        XCTAssertEqual(checkedVol1.bookmarkedPages, [42])
    }

    // MARK: - 3. RemoteSource 书库目录绑定管理

    func testRemoteSourceLibraryFolderManagement() {
        let source = RemoteSource(name: "NAS", protocolType: .smb, hostURL: "smb://192.168.1.50")
        XCTAssertFalse(source.hasLibraryFolder("smb://192.168.1.50/Comics"))

        source.addLibraryFolder("smb://192.168.1.50/Comics/")
        XCTAssertTrue(source.hasLibraryFolder("smb://192.168.1.50/Comics"))
        XCTAssertEqual(source.libraryFolders.count, 1)

        source.addLibraryFolder("smb://192.168.1.50/Comics") // 去重
        XCTAssertEqual(source.libraryFolders.count, 1)

        source.removeLibraryFolder("smb://192.168.1.50/Comics")
        XCTAssertTrue(source.libraryFolders.isEmpty)
    }
}

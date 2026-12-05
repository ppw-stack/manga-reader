import XCTest
@testable import MangaReaderCore

final class StorageImportTests: XCTestCase {
    /// 回归：源文件已位于 LocalComics 目录时（如内置示例漫画），导入不得删除自身。
    func testImportLocalFileKeepsFileAlreadyInLocalComicsDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("storage-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(rootDirectory: root)

        let file = storage.localComicsDirectory.appendingPathComponent("demo.cbz")
        try Data("payload".utf8).write(to: file)

        let result = try storage.importLocalFile(from: file)

        XCTAssertEqual(result.standardizedFileURL, file.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: file), Data("payload".utf8))
    }

    func testImportLocalFileCopiesExternalFileAndOverwritesSameName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("storage-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(rootDirectory: root)

        let external = root.appendingPathComponent("external/demo.cbz")
        try FileManager.default.createDirectory(at: external.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: external)
        _ = try storage.importLocalFile(from: external)

        try Data("v2".utf8).write(to: external)
        let result = try storage.importLocalFile(from: external)

        XCTAssertEqual(try Data(contentsOf: result), Data("v2".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: external.path))
    }
}

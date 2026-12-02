import Foundation
import Unrar

public enum RarArchiveError: Error, LocalizedError {
    case pageOutOfRange(Int)
    case emptyArchive

    public var errorDescription: String? {
        switch self {
        case .pageOutOfRange(let idx): return "CBR/RAR 页码越界 (\(idx))"
        case .emptyArchive: return "CBR/RAR 压缩包中未找到可读取的图片"
        }
    }
}

/// RAR4 / RAR5 / CBR 真实解包器（基于 Unrar.swift，支持单页提取、ComicInfo 解析与无损重打包为 CBZ，Sprint 3）
public final class RarArchiveReader: @unchecked Sendable {
    public let fileURL: URL
    private let archive: Unrar.Archive
    public let imageEntries: [Unrar.Entry]
    public let comicInfoEntry: Unrar.Entry?

    public init(url: URL, password: String? = nil) throws {
        self.fileURL = url
        let arc = try Unrar.Archive(fileURL: url, password: password)
        self.archive = arc
        let all = try arc.entries()
        self.imageEntries = all
            .filter { !$0.directory && ArchiveEntryFilter.isImageEntry($0.fileName) }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        self.comicInfoEntry = all.first { !$0.directory && ArchiveEntryFilter.isComicInfoXML($0.fileName) }
    }

    public var pageCount: Int { imageEntries.count }

    public func readImageData(at index: Int) throws -> Data {
        guard index >= 0, index < imageEntries.count else {
            throw RarArchiveError.pageOutOfRange(index)
        }
        return try archive.extract(imageEntries[index])
    }

    public func readComicInfoData() throws -> Data? {
        guard let entry = comicInfoEntry else { return nil }
        return try archive.extract(entry)
    }

    /// 无损重打包为 CBZ（ZIP Store 模式，保留 ComicInfo.xml 与全部自然排序图片）
    public func repackageToCBZ(destinationURL: URL) throws {
        guard !imageEntries.isEmpty else { throw RarArchiveError.emptyArchive }
        var zipInputs: [ZipArchiveWriter.InputEntry] = []
        if let xmlData = try readComicInfoData() {
            zipInputs.append(.init(name: "ComicInfo.xml", data: xmlData))
        }
        for entry in imageEntries {
            try autoreleasepool {
                let data = try archive.extract(entry)
                zipInputs.append(.init(name: entry.fileName, data: data))
            }
        }
        try ZipArchiveWriter.writeStoreArchive(entries: zipInputs, to: destinationURL)
    }
}

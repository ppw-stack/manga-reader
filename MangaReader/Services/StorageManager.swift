import Foundation

public struct StorageBreakdown: Sendable, Equatable {
    public let localComicsBytes: Int64
    public let tempCacheBytes: Int64
    public let thumbnailsBytes: Int64

    public init(localComicsBytes: Int64, tempCacheBytes: Int64, thumbnailsBytes: Int64) {
        self.localComicsBytes = localComicsBytes
        self.tempCacheBytes = tempCacheBytes
        self.thumbnailsBytes = thumbnailsBytes
    }

    public var totalBytes: Int64 {
        localComicsBytes + tempCacheBytes + thumbnailsBytes
    }

    public var localRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(localComicsBytes) / Double(totalBytes)
    }

    public var tempCacheRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(tempCacheBytes) / Double(totalBytes)
    }

    public var thumbnailsRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(thumbnailsBytes) / Double(totalBytes)
    }

    public static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// 本地漫画、流式与临时解压缓存、封面缩略图空间统计与一键清理 (SPEC §5.2 & §2.2)
public final class StorageManager: @unchecked Sendable {
    public static let shared = StorageManager()

    public let rootDirectory: URL
    public let localComicsDirectory: URL
    public let tempCacheDirectory: URL
    public let thumbnailsDirectory: URL

    public init(rootDirectory: URL? = nil) {
        let base = rootDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MangaReader", isDirectory: true)
        self.rootDirectory = base
        self.localComicsDirectory = base.appendingPathComponent("LocalComics", isDirectory: true)
        self.tempCacheDirectory = base.appendingPathComponent("TempExtractionCache", isDirectory: true)
        self.thumbnailsDirectory = base.appendingPathComponent("Thumbnails", isDirectory: true)
        ensureDirectoriesExist()
    }

    public func ensureDirectoriesExist() {
        let fm = FileManager.default
        for dir in [rootDirectory, localComicsDirectory, tempCacheDirectory, thumbnailsDirectory] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// 沙盒容器 UUID 变更兼容解析：同时支持新版纯文件名（如 `abc.jpg`）与旧版绝对路径，
    /// 即使 iOS 覆盖升级/SideStore 重签导致容器 UUID 变化也能自动定位到当前 `Thumbnails/` 下的真实文件。
    public func resolveThumbnailURL(for storedPath: String?) -> URL? {
        guard let raw = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.hasPrefix("bundle://") else {
            return nil
        }
        let fm = FileManager.default
        if raw.hasPrefix("/"), fm.fileExists(atPath: raw) {
            return URL(fileURLWithPath: raw)
        }
        let fileName = (raw as NSString).lastPathComponent
        guard !fileName.isEmpty else { return nil }
        let candidate = thumbnailsDirectory.appendingPathComponent(fileName)
        if fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    public func calculateBreakdown() -> StorageBreakdown {
        StorageBreakdown(
            localComicsBytes: directorySize(at: localComicsDirectory),
            tempCacheBytes: directorySize(at: tempCacheDirectory),
            thumbnailsBytes: directorySize(at: thumbnailsDirectory)
        )
    }

    /// 一键清理流式与临时解压缓存，返回释放的字节数
    @discardableResult
    public func clearTemporaryCache() throws -> Int64 {
        let before = directorySize(at: tempCacheDirectory)
        let fm = FileManager.default
        if fm.fileExists(atPath: tempCacheDirectory.path) {
            let items = try fm.contentsOfDirectory(at: tempCacheDirectory, includingPropertiesForKeys: nil)
            for item in items {
                try fm.removeItem(at: item)
            }
        }
        return before
    }

    public func importLocalFile(from sourceURL: URL) throws -> URL {
        ensureDirectoriesExist()
        let dest = localComicsDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        // 源文件已在本地书库目录内（如内置示例漫画）：无需复制，避免先删除自身导致导入失败
        if sourceURL.resolvingSymlinksInPath().standardizedFileURL == dest.resolvingSymlinksInPath().standardizedFileURL {
            return dest
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: sourceURL, to: dest)
        return dest
    }

    public func listLocalComicFiles() -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: localComicsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    private func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}

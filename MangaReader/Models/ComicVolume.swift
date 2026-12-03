import Foundation
import SwiftData

public enum VolumeCacheState: String, Sendable {
    case cachedLocally      // 已离线缓存 (arrow.down.circle.fill #007AFF)
    case streamingCloud     // 仅云端流式 (icloud.and.arrow.down #9CA3AF)
    case downloadRequired   // 非流式需下载 (arrow.down.circle #FF9500)
}

@Model
public final class ComicVolume {
    @Attribute(.unique) public var id: UUID
    public var title: String               // 如 "第 4 卷 · 苍穹之翼"
    public var volumeNumber: Double
    public var fileFormat: String          // "CBZ", "CBR", "ZIP", "PDF", "7Z"
    public var fileSizeBytes: Int64
    public var remotePath: String?
    public var remoteSourceID: UUID?
    public var localCachePath: String?     // 非空表示已离线缓存
    public var totalPages: Int
    public var currentPage: Int            // 1-based
    public var isRead: Bool
    public var coverOffset: Int            // 双页模式封面偏移：0, +1, -1
    public var autoDetectedRTL: Bool
    public var bookmarkedPages: [Int]
    public var series: ComicSeries?

    public init(
        id: UUID = UUID(),
        title: String,
        volumeNumber: Double,
        fileFormat: String = "CBZ",
        fileSizeBytes: Int64 = 0,
        remotePath: String? = nil,
        remoteSourceID: UUID? = nil,
        localCachePath: String? = nil,
        totalPages: Int = 1,
        currentPage: Int = 1,
        isRead: Bool = false,
        coverOffset: Int = 0,
        autoDetectedRTL: Bool = true,
        bookmarkedPages: [Int] = [],
        series: ComicSeries? = nil
    ) {
        self.id = id
        self.title = title
        self.volumeNumber = volumeNumber
        self.fileFormat = fileFormat.uppercased()
        self.fileSizeBytes = fileSizeBytes
        self.remotePath = remotePath
        self.remoteSourceID = remoteSourceID
        self.localCachePath = localCachePath
        self.totalPages = max(0, totalPages)
        self.currentPage = totalPages > 0 ? min(max(1, currentPage), totalPages) : 1
        self.isRead = isRead
        self.coverOffset = coverOffset
        self.autoDetectedRTL = autoDetectedRTL
        self.bookmarkedPages = bookmarkedPages
        self.series = series
    }

    public var progressRatio: Double {
        guard totalPages > 0 else { return 0 }
        if isRead { return 1.0 }
        return min(max(Double(currentPage) / Double(totalPages), 0), 1)
    }

    public var progressPercent: Int {
        Int((progressRatio * 100).rounded())
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    /// 解析本地缓存文件真实路径（兼容 App 覆盖安装后沙盒容器 UUID 变化）
    public var resolvedLocalCacheURL: URL? {
        guard let path = localCachePath, !path.isEmpty else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let fileName = (path as NSString).lastPathComponent
        guard !fileName.isEmpty else { return nil }
        let inLocal = StorageManager.shared.localComicsDirectory.appendingPathComponent(fileName)
        if fm.fileExists(atPath: inLocal.path) {
            return inLocal
        }
        let inTemp = StorageManager.shared.tempCacheDirectory.appendingPathComponent(fileName)
        if fm.fileExists(atPath: inTemp.path) {
            return inTemp
        }
        return nil
    }

    /// 离线缓存状态与“已读”状态彻底解耦 (SPEC §3.3)
    public var cacheState: VolumeCacheState {
        if resolvedLocalCacheURL != nil {
            return .cachedLocally
        }
        let nonStreamable: Set<String> = ["CBR", "RAR", "7Z", "CB7"]
        if nonStreamable.contains(fileFormat.uppercased()) {
            return .downloadRequired
        }
        return .streamingCloud
    }

    /// 双向进度同步防回退 (SPEC §7.4)：绝不将服务端已标记为“已读完”的作品倒退覆盖为“阅读中”
    public func mergeProgress(remotePage: Int, remoteIsRead: Bool) {
        if self.isRead || remoteIsRead {
            self.isRead = true
            self.currentPage = max(self.totalPages, max(self.currentPage, remotePage))
            return
        }
        let clampedRemote = min(max(1, remotePage), max(1, totalPages))
        if clampedRemote > self.currentPage {
            self.currentPage = clampedRemote
        }
        if self.currentPage >= self.totalPages && self.totalPages > 0 {
            self.isRead = true
        }
    }
}

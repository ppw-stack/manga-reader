import Foundation
import SwiftData

public enum ReadingDirection: String, Codable, CaseIterable, Sendable {
    case rtl        // 日漫右翻（默认自动识别）
    case ltr        // 美漫/国漫左翻
    case webtoon    // 条漫垂直无缝滚动

    public var displayName: String {
        switch self {
        case .rtl: return "右翻 (RTL)"
        case .ltr: return "左翻 (LTR)"
        case .webtoon: return "条漫瀑布流"
        }
    }

    public var shortBadge: String {
        switch self {
        case .rtl: return "日漫右翻 RTL"
        case .ltr: return "左翻 LTR"
        case .webtoon: return "条漫模式"
        }
    }
}

public enum SourceProtocol: String, Codable, CaseIterable, Sendable {
    case local
    case smb
    case webdav
    case opds
    case kavita
    case icloud
    case guangyapan

    public var displayName: String {
        switch self {
        case .local: return "本地"
        case .smb: return "SMB"
        case .webdav: return "WebDAV"
        case .opds: return "OPDS"
        case .kavita: return "Kavita"
        case .icloud: return "iCloud Drive"
        case .guangyapan: return "光鸭网盘"
        }
    }

    public var badgeText: String {
        switch self {
        case .local: return "本地"
        case .smb: return "NAS"
        case .webdav: return "WebDAV"
        case .opds: return "OPDS"
        case .kavita: return "Kavita"
        case .icloud: return "iCloud"
        case .guangyapan: return "光鸭"
        }
    }

    public var symbolName: String {
        switch self {
        case .local: return "internaldrive"
        case .smb: return "server.rack"
        case .webdav: return "globe"
        case .opds: return "books.vertical"
        case .kavita: return "books.vertical.fill"
        case .icloud: return "icloud"
        case .guangyapan: return "cloud.fill"
        }
    }
}

@Model
public final class ComicSeries {
    @Attribute(.unique) public var id: UUID
    public var title: String
    public var author: String
    public var summary: String
    public var tags: [String]
    public var coverCachePath: String?
    public var sourceType: SourceProtocol
    public var sourceName: String          // 如 "家庭 NAS · 流式直读"
    public var remoteSourceID: UUID?       // 关联的远程源 ID（本地导入为 nil）
    public var remoteFolderURL: String?    // 关联的远程书库扫描目录 URL
    public var defaultDirection: ReadingDirection
    public var isPrivateVault: Bool        // 是否归入 Face ID 隐私书架
    public var lastReadAt: Date?
    public var collectionName: String?
    public var isOngoing: Bool
    @Relationship(deleteRule: .cascade, inverse: \ComicVolume.series)
    public var volumes: [ComicVolume] = []

    public init(
        id: UUID = UUID(),
        title: String,
        author: String = "未知作者",
        summary: String = "",
        tags: [String] = [],
        coverCachePath: String? = nil,
        sourceType: SourceProtocol = .local,
        sourceName: String = "本地导入",
        remoteSourceID: UUID? = nil,
        remoteFolderURL: String? = nil,
        defaultDirection: ReadingDirection = .rtl,
        isPrivateVault: Bool = false,
        lastReadAt: Date? = nil,
        collectionName: String? = nil,
        isOngoing: Bool = true
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.summary = summary
        self.tags = tags
        self.coverCachePath = coverCachePath
        self.sourceType = sourceType
        self.sourceName = sourceName
        self.remoteSourceID = remoteSourceID
        self.remoteFolderURL = remoteFolderURL
        self.defaultDirection = defaultDirection
        self.isPrivateVault = isPrivateVault
        self.lastReadAt = lastReadAt
        self.collectionName = collectionName
        self.isOngoing = isOngoing
    }

    public var sortedVolumes: [ComicVolume] {
        volumes.sorted { lhs, rhs in
            if lhs.volumeNumber != rhs.volumeNumber {
                return lhs.volumeNumber < rhs.volumeNumber
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    public var activeVolume: ComicVolume? {
        if let inProgress = sortedVolumes.last(where: { $0.currentPage > 1 && !$0.isRead }) {
            return inProgress
        }
        if let firstUnread = sortedVolumes.first(where: { !$0.isRead }) {
            return firstUnread
        }
        return sortedVolumes.last
    }

    public var primaryFormat: String {
        activeVolume?.fileFormat ?? sortedVolumes.first?.fileFormat ?? "CBZ"
    }

    public var overallProgressRatio: Double {
        guard !volumes.isEmpty else { return 0 }
        let sum = volumes.reduce(0.0) { $0 + ($1.isRead ? 1.0 : $1.progressRatio) }
        return min(max(sum / Double(volumes.count), 0), 1)
    }

    public var overallProgressPercent: Int {
        Int((overallProgressRatio * 100).rounded())
    }

    /// 解析当前沙盒中真实可读的封面缩略图 URL（兼容旧版绝对路径与新版纯文件名）
    public var resolvedCoverURL: URL? {
        StorageManager.shared.resolveThumbnailURL(for: coverCachePath)
    }

    /// 封面是否真实可用（内置 bundle 资源或沙盒内真实存在的文件）
    public var hasValidCover: Bool {
        guard let coverCachePath, !coverCachePath.isEmpty else { return false }
        if coverCachePath.hasPrefix("bundle://") { return true }
        return resolvedCoverURL != nil
    }
}

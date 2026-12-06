import Foundation
import SwiftData

public enum TrackingProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case bangumi
    case anilist

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bangumi: return "Bangumi"
        case .anilist: return "AniList"
        }
    }

    public var keychainAccount: String {
        "tracking_cred_\(rawValue)"
    }

    public var metadataProvider: MetadataSourceProvider {
        switch self {
        case .bangumi: return .bangumi
        case .anilist: return .anilist
        }
    }

    public init?(metadataProvider: MetadataSourceProvider) {
        switch metadataProvider {
        case .bangumi: self = .bangumi
        case .anilist: self = .anilist
        case .auto, .mangadex: return nil
        }
    }
}

/// 第三方进度追踪绑定模型（Bangumi / AniList，SPEC v1.2 §3.1 & §5）
@Model
public final class TrackingBinding {
    @Attribute(.unique) public var id: UUID
    public var provider: String            // "bangumi" | "anilist"
    public var remoteSubjectID: String     // 远端条目 ID
    public var remoteTitle: String
    public var remoteScore: Double?
    public var lastSyncedChapter: Double
    public var lastSyncedAt: Date?
    public var series: ComicSeries?

    public init(
        id: UUID = UUID(),
        provider: TrackingProvider,
        remoteSubjectID: String,
        remoteTitle: String,
        remoteScore: Double? = nil,
        lastSyncedChapter: Double = 0,
        lastSyncedAt: Date? = nil,
        series: ComicSeries? = nil
    ) {
        self.id = id
        self.provider = provider.rawValue
        self.remoteSubjectID = remoteSubjectID
        self.remoteTitle = remoteTitle
        self.remoteScore = remoteScore
        self.lastSyncedChapter = lastSyncedChapter
        self.lastSyncedAt = lastSyncedAt
        self.series = series
    }

    public var providerEnum: TrackingProvider {
        TrackingProvider(rawValue: provider) ?? .bangumi
    }
}

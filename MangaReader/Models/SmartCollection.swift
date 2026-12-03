import Foundation
import SwiftData

public enum SmartCollectionReadingStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case any = "不限"
    case inProgress = "阅读中"
    case unread = "未读"
    case completed = "已读完"

    public var id: String { rawValue }
}

public struct SmartCollectionRule: Codable, Sendable, Equatable {
    public var readingStatus: SmartCollectionReadingStatus
    public var offlineOnly: Bool
    public var direction: ReadingDirection?
    public var sourceType: SourceProtocol?
    public var tagKeyword: String?
    public var recentDays: Int?

    public init(
        readingStatus: SmartCollectionReadingStatus = .any,
        offlineOnly: Bool = false,
        direction: ReadingDirection? = nil,
        sourceType: SourceProtocol? = nil,
        tagKeyword: String? = nil,
        recentDays: Int? = nil
    ) {
        self.readingStatus = readingStatus
        self.offlineOnly = offlineOnly
        self.direction = direction
        self.sourceType = sourceType
        self.tagKeyword = tagKeyword
        self.recentDays = recentDays
    }

    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    public static func decoded(from data: Data) -> SmartCollectionRule {
        (try? JSONDecoder().decode(SmartCollectionRule.self, from: data)) ?? SmartCollectionRule()
    }
}

/// 智能合集规则持久化模型 (SPEC v1.2 §4.1 & §5)
@Model
public final class SmartCollection {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var iconName: String
    public var filterRuleJSON: Data
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "sparkles.rectangle.stack",
        rule: SmartCollectionRule,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.filterRuleJSON = rule.encoded()
        self.sortOrder = sortOrder
    }

    public var rule: SmartCollectionRule {
        get { SmartCollectionRule.decoded(from: filterRuleJSON) }
        set { filterRuleJSON = newValue.encoded() }
    }
}

public struct BuiltInSmartCollection: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let iconName: String
    public let rule: SmartCollectionRule

    public static let all: [BuiltInSmartCollection] = [
        BuiltInSmartCollection(
            id: "builtin_recent_unfinished",
            name: "近期未读完",
            subtitle: "30 天内读过且尚未完结",
            iconName: "clock.arrow.circlepath",
            rule: SmartCollectionRule(readingStatus: .inProgress, recentDays: 30)
        ),
        BuiltInSmartCollection(
            id: "builtin_offline_ready",
            name: "本地离线可读",
            subtitle: "已缓存到本地，断网/登机随时看",
            iconName: "arrow.down.circle.fill",
            rule: SmartCollectionRule(offlineOnly: true)
        ),
        BuiltInSmartCollection(
            id: "builtin_rtl_manga",
            name: "日漫单行本",
            subtitle: "右翻 RTL 阅读方向作品",
            iconName: "book.pages.fill",
            rule: SmartCollectionRule(direction: .rtl)
        )
    ]
}

public enum SmartCollectionEvaluator {
    public static func matches(
        series: ComicSeries,
        rule: SmartCollectionRule,
        now: Date = Date()
    ) -> Bool {
        // 1. 阅读状态
        let progress = series.overallProgressRatio
        switch rule.readingStatus {
        case .any:
            break
        case .inProgress:
            guard progress > 0 && progress < 1.0 else { return false }
        case .unread:
            guard progress == 0 else { return false }
        case .completed:
            guard !series.volumes.isEmpty && progress >= 1.0 else { return false }
        }

        // 2. 近期活跃天数
        if let days = rule.recentDays, days > 0 {
            guard let lastRead = series.lastReadAt else { return false }
            let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
            guard lastRead >= cutoff else { return false }
        }

        // 3. 本地离线可读
        if rule.offlineOnly {
            let hasOffline = series.volumes.contains { $0.resolvedLocalCacheURL != nil }
            guard hasOffline else { return false }
        }

        // 4. 阅读方向
        if let dir = rule.direction {
            guard series.defaultDirection == dir else { return false }
        }

        // 5. 数据源类型
        if let src = rule.sourceType {
            guard series.sourceType == src else { return false }
        }

        // 6. 标签关键词
        if let kw = rule.tagKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            let matchedTag = series.tags.contains { $0.localizedCaseInsensitiveContains(kw) }
            let matchedTitle = series.title.localizedCaseInsensitiveContains(kw)
            guard matchedTag || matchedTitle else { return false }
        }

        return true
    }

    public static func filter(
        seriesList: [ComicSeries],
        rule: SmartCollectionRule,
        now: Date = Date()
    ) -> [ComicSeries] {
        seriesList.filter { matches(series: $0, rule: rule, now: now) }
    }
}

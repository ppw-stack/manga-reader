import Foundation

public struct HeatmapDayStat: Identifiable, Sendable, Equatable {
    public let date: Date
    public let durationSeconds: Int
    public let pagesRead: Int
    /// 0 = 无阅读, 1...4 = 活跃度阶梯
    public let intensityLevel: Int

    public var id: Date { date }
}

public struct TagStatItem: Identifiable, Sendable, Equatable {
    public let tag: String
    public let count: Int
    public let ratio: Double

    public var id: String { tag }
}

public struct ReadingStatsSummary: Sendable, Equatable {
    public let totalDurationSeconds: Int
    public let totalPagesRead: Int
    public let completedVolumesCount: Int
    public let activeDaysCount: Int
    public let heatmap90Days: [HeatmapDayStat]
    public let topTags: [TagStatItem]

    public var formattedTotalDuration: String {
        let hours = totalDurationSeconds / 3600
        let minutes = (totalDurationSeconds % 3600) / 60
        if hours > 0 {
            return "\(hours)小时 \(minutes)分钟"
        }
        if minutes > 0 {
            return "\(minutes)分钟"
        }
        return "\(totalDurationSeconds)秒"
    }
}

/// 纯本地阅读统计聚合器 (SPEC v1.2 §4.2)
public enum ReadingStatsAggregator {
    public struct LogSnapshot: Sendable {
        public let seriesID: UUID
        public let startedAt: Date
        public let durationSeconds: Int
        public let pagesRead: Int

        public init(seriesID: UUID, startedAt: Date, durationSeconds: Int, pagesRead: Int) {
            self.seriesID = seriesID
            self.startedAt = startedAt
            self.durationSeconds = durationSeconds
            self.pagesRead = pagesRead
        }
    }

    public struct SeriesTagSnapshot: Sendable {
        public let seriesID: UUID
        public let tags: [String]
        public let completedVolumes: Int
        public let isPrivateVault: Bool

        public init(seriesID: UUID, tags: [String], completedVolumes: Int, isPrivateVault: Bool) {
            self.seriesID = seriesID
            self.tags = tags
            self.completedVolumes = completedVolumes
            self.isPrivateVault = isPrivateVault
        }
    }

    public static func aggregate(
        logs: [LogSnapshot],
        series: [SeriesTagSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ReadingStatsSummary {
        let publicSeries = series.filter { !$0.isPrivateVault }
        let privateIDs = Set(series.filter(\.isPrivateVault).map(\.seriesID))
        let publicLogs = logs.filter { !privateIDs.contains($0.seriesID) }

        let totalDuration = publicLogs.reduce(0) { $0 + max(0, $1.durationSeconds) }
        let totalPages = publicLogs.reduce(0) { $0 + max(0, $1.pagesRead) }
        let completedVolumes = publicSeries.reduce(0) { $0 + max(0, $1.completedVolumes) }

        // 按自然日聚合近 90 天热力图
        let todayStart = calendar.startOfDay(for: now)
        var dailyDuration: [Date: Int] = [:]
        var dailyPages: [Date: Int] = [:]
        for log in publicLogs {
            let day = calendar.startOfDay(for: log.startedAt)
            dailyDuration[day, default: 0] += max(0, log.durationSeconds)
            dailyPages[day, default: 0] += max(0, log.pagesRead)
        }

        let maxDailySeconds = max(1, dailyDuration.values.max() ?? 0)
        var heatmap: [HeatmapDayStat] = []
        heatmap.reserveCapacity(90)
        var activeDays = 0

        for offset in stride(from: -89, through: 0, by: 1) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let dur = dailyDuration[day] ?? 0
            let pages = dailyPages[day] ?? 0
            let level: Int
            if dur == 0 && pages == 0 {
                level = 0
            } else {
                activeDays += 1
                let ratio = Double(dur) / Double(maxDailySeconds)
                if ratio >= 0.75 { level = 4 }
                else if ratio >= 0.45 { level = 3 }
                else if ratio >= 0.15 { level = 2 }
                else { level = 1 }
            }
            heatmap.append(HeatmapDayStat(date: day, durationSeconds: dur, pagesRead: pages, intensityLevel: level))
        }

        // 统计最常阅读标签（优先按阅读流水加权，若无流水则按公开书架标签分布聚合）
        var tagCounts: [String: Int] = [:]
        let tagsBySeries = Dictionary(uniqueKeysWithValues: publicSeries.map { ($0.seriesID, $0.tags) })
        if !publicLogs.isEmpty {
            for log in publicLogs {
                for tag in tagsBySeries[log.seriesID] ?? [] where !tag.isEmpty {
                    tagCounts[tag, default: 0] += max(1, log.pagesRead)
                }
            }
        }
        if tagCounts.isEmpty {
            for s in publicSeries {
                for tag in s.tags where !tag.isEmpty {
                    tagCounts[tag, default: 0] += 1
                }
            }
        }

        let maxTagCount = max(1, tagCounts.values.max() ?? 1)
        let topTags = tagCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(8)
            .map { TagStatItem(tag: $0.key, count: $0.value, ratio: Double($0.value) / Double(maxTagCount)) }

        return ReadingStatsSummary(
            totalDurationSeconds: totalDuration,
            totalPagesRead: totalPages,
            completedVolumesCount: completedVolumes,
            activeDaysCount: activeDays,
            heatmap90Days: heatmap,
            topTags: topTags
        )
    }
}

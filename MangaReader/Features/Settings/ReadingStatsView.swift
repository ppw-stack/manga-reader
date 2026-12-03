import SwiftUI
import SwiftData

/// 纯本地阅读统计与近 90 天热力图视图 (SPEC v1.2 §4.2)
struct ReadingStatsView: View {
    @Query(sort: \ReadingSessionLog.startedAt, order: .reverse)
    private var logs: [ReadingSessionLog]

    @Query
    private var allSeries: [ComicSeries]

    private var summary: ReadingStatsSummary {
        let logSnapshots = logs.map {
            ReadingStatsAggregator.LogSnapshot(
                seriesID: $0.seriesID,
                startedAt: $0.startedAt,
                durationSeconds: $0.durationSeconds,
                pagesRead: $0.pagesRead
            )
        }
        let seriesSnapshots = allSeries.map { s in
            ReadingStatsAggregator.SeriesTagSnapshot(
                seriesID: s.id,
                tags: s.tags,
                completedVolumes: s.volumes.filter(\.isRead).count,
                isPrivateVault: s.isPrivateVault
            )
        }
        return ReadingStatsAggregator.aggregate(logs: logSnapshots, series: seriesSnapshots)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overviewMetricsRow
                heatmapCard
                topTagsCard
                privacyFooter
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.vertical, 16)
        }
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle("本地阅读统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var overviewMetricsRow: some View {
        HStack(spacing: 10) {
            metricTile(title: "总阅读时长", value: summary.formattedTotalDuration, icon: "clock.fill")
            metricTile(title: "累计翻页", value: "\(summary.totalPagesRead) 页", icon: "book.pages.fill")
            metricTile(title: "已读完", value: "\(summary.completedVolumesCount) 卷", icon: "checkmark.seal.fill")
        }
    }

    private func metricTile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ThemeTokens.accentPrimary)
            Text(value)
                .font(.system(size: 16, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(ThemeTokens.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .lightSurfaceCard(cornerRadius: 14)
    }

    private var heatmapCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("近 90 天阅读活跃热力图")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Spacer()
                Text("活跃 \(summary.activeDaysCount) 天")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.accentPrimary)
            }

            let columns = Array(repeating: GridItem(.fixed(14), spacing: 4), count: 7)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: columns, spacing: 4) {
                    ForEach(summary.heatmap90Days) { day in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(heatmapColor(for: day.intensityLevel))
                            .frame(width: 14, height: 14)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 5) {
                Spacer()
                Text("少")
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.textMuted)
                ForEach(0...4, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(heatmapColor(for: level))
                        .frame(width: 11, height: 11)
                }
                Text("多")
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.textMuted)
            }
        }
        .padding(14)
        .lightSurfaceCard()
    }

    private func heatmapColor(for level: Int) -> Color {
        switch level {
        case 0: return ThemeTokens.borderSubtle.opacity(0.6)
        case 1: return ThemeTokens.accentPrimary.opacity(0.25)
        case 2: return ThemeTokens.accentPrimary.opacity(0.50)
        case 3: return ThemeTokens.accentPrimary.opacity(0.75)
        default: return ThemeTokens.accentPrimary
        }
    }

    private var topTagsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最常阅读标签分布")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(ThemeTokens.textPrimary)

            if summary.topTags.isEmpty {
                Text("暂无标签数据，刮削漫画元数据或开始阅读后自动统计。")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.textSecondary)
            } else {
                VStack(spacing: 10) {
                    ForEach(summary.topTags) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.tag)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                Spacer()
                                Text("\(item.count)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(ThemeTokens.canvasBase)
                                    Capsule()
                                        .fill(ThemeTokens.accentPrimary)
                                        .frame(width: max(8, geo.size.width * item.ratio))
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }
        }
        .padding(14)
        .lightSurfaceCard()
    }

    private var privacyFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .font(.caption)
                .foregroundStyle(ThemeTokens.textMuted)
            Text("100% 纯本地计算与存储，无痕模式与隐私书架不计入统计。")
                .font(.caption)
                .foregroundStyle(ThemeTokens.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
    }
}

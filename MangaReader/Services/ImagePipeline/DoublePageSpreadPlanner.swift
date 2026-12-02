import Foundation

public struct PageSpread: Sendable, Equatable {
    /// 1-based 页码列表（单页独占时为 1 个元素，双页拼合时为 2 个元素）
    public let pages: [Int]
    public let isWideSolo: Bool

    public init(pages: [Int], isWideSolo: Bool = false) {
        self.pages = pages
        self.isWideSolo = isWideSolo
    }
}

/// iPadOS 与横屏双页阅读器排版规划器 (SPEC §6)
/// 支持：
/// 1. 首卷封面偏移校正（0 / +1 / -1）以对齐跨页彩绘
/// 2. 宽图跨页自动独占（width > height 时单页居中独占整屏，不强行与下一页拼合）
public enum DoublePageSpreadPlanner {
    public static func buildSpreads(
        totalPages: Int,
        coverOffset: Int = 0,
        widePageIndices: Set<Int> = []
    ) -> [PageSpread] {
        guard totalPages > 0 else { return [] }

        var spreads: [PageSpread] = []
        var cursor = 1

        // 封面偏移：coverOffset >= 1 时第 1 页（封面）单独成页，使后续跨页彩绘精准对齐
        if coverOffset >= 1 && cursor <= totalPages {
            let isWide = widePageIndices.contains(cursor)
            spreads.append(PageSpread(pages: [cursor], isWideSolo: isWide))
            cursor += 1
        }

        while cursor <= totalPages {
            if widePageIndices.contains(cursor) {
                spreads.append(PageSpread(pages: [cursor], isWideSolo: true))
                cursor += 1
                continue
            }

            let next = cursor + 1
            if next <= totalPages && !widePageIndices.contains(next) {
                spreads.append(PageSpread(pages: [cursor, next], isWideSolo: false))
                cursor += 2
            } else {
                spreads.append(PageSpread(pages: [cursor], isWideSolo: false))
                cursor += 1
            }
        }

        return spreads
    }
}

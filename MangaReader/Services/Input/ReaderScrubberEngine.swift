import CoreGraphics
import Foundation

/// 进度条变速精调档位（SPEC v1.3 §2.2）
public enum ScrubSpeedTier: Equatable, Sendable {
    /// 垂直偏移 < 40pt：1.0x 原速
    case normal
    /// 垂直偏移 40pt ~ 100pt：0.5x 半速精调
    case half
    /// 垂直偏移 >= 100pt：0.25x 逐页微调
    case quarter

    public var multiplier: CGFloat {
        switch self {
        case .normal: return 1.0
        case .half: return 0.5
        case .quarter: return 0.25
        }
    }

    public var badgeLabel: String? {
        switch self {
        case .normal: return nil
        case .half: return "0.5× 精调"
        case .quarter: return "0.25× 微调"
        }
    }
}

/// RTL / LTR 变速进度条引擎与防误跳撤销判定（SPEC v1.3 §2.2）
public struct ReaderScrubberEngine: Equatable, Sendable {
    /// 触发「返回 P.xxx」撤销胶囊的最小跳页跨度
    public static let undoJumpPageThreshold: Int = 5

    public private(set) var originPage: Int = 1
    public private(set) var fractionalPage: CGFloat = 1
    public private(set) var lastDragX: CGFloat = 0
    public private(set) var speedTier: ScrubSpeedTier = .normal
    public private(set) var isActive: Bool = false

    public init() {}

    /// 根据垂直偏离距离 Δy（绝对值 pt）计算变速档位
    public static func speedTier(forVerticalOffset verticalOffset: CGFloat) -> ScrubSpeedTier {
        let dy = abs(verticalOffset)
        if dy >= 100 {
            return .quarter
        } else if dy >= 40 {
            return .half
        }
        return .normal
    }

    /// 开始拖拽：记录原始页码锚点与起始 X 坐标
    public mutating func begin(currentPage: Int, startX: CGFloat, totalPages: Int) {
        let clampedTotal = max(1, totalPages)
        let clampedPage = min(max(currentPage, 1), clampedTotal)
        originPage = clampedPage
        fractionalPage = CGFloat(clampedPage)
        lastDragX = startX
        speedTier = .normal
        isActive = true
    }

    /// 更新拖拽位置，返回计算后的目标页码
    public mutating func update(
        currentX: CGFloat,
        verticalOffset: CGFloat,
        trackWidth: CGFloat,
        totalPages: Int,
        isRTL: Bool
    ) -> Int {
        let clampedTotal = max(1, totalPages)
        guard clampedTotal > 1 else { return 1 }

        let safeWidth = max(1, trackWidth)
        let tier = Self.speedTier(forVerticalOffset: verticalOffset)
        speedTier = tier

        let deltaX = currentX - lastDragX
        lastDragX = currentX

        // 原速档位且几乎无垂直偏移时直接绝对定位，保持跟手；
        // 进入 0.5x / 0.25x 精调档位或已偏移后按增量 × 倍率映射，避免切档瞬间跳页。
        let logicalDeltaRatio = (isRTL ? -deltaX : deltaX) / safeWidth
        let pageDelta = logicalDeltaRatio * CGFloat(clampedTotal - 1) * tier.multiplier
        fractionalPage = min(max(fractionalPage + pageDelta, 1), CGFloat(clampedTotal))

        return min(max(Int(fractionalPage.rounded()), 1), clampedTotal)
    }

    /// 结束拖拽：若跳转跨度 >= 5 页则返回应展示的撤销目标页码（originPage），否则返回 nil
    public mutating func end(finalPage: Int) -> Int? {
        defer {
            isActive = false
            speedTier = .normal
        }
        return Self.shouldOfferUndo(originPage: originPage, finalPage: finalPage) ? originPage : nil
    }

    public static func shouldOfferUndo(originPage: Int, finalPage: Int) -> Bool {
        abs(finalPage - originPage) >= undoJumpPageThreshold
    }
}

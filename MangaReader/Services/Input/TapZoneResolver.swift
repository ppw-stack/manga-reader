import Foundation
import CoreGraphics

/// 3×3 九宫格翻页热区解析器 (SPEC §5.2)
/// 输入归一化点击坐标 (0...1, 0...1) 与热区预设，返回逻辑动作（下一页 / 上一页 / 呼出 HUD）。
public enum TapZoneResolver {
    public static func resolve(
        normalizedPoint: CGPoint,
        preset: TapZonePreset,
        direction: ReadingDirection
    ) -> ReaderInputAction {
        let x = min(max(normalizedPoint.x, 0), 1)
        let y = min(max(normalizedPoint.y, 0), 1)

        // 中央区域固定呼出/隐藏 HUD
        let inCenterX = x >= 0.30 && x <= 0.70
        let inCenterY = y >= 0.25 && y <= 0.75
        if inCenterX && inCenterY {
            return .toggleHUD
        }

        switch preset {
        case .rightHandedRTL:
            // 日漫右翻：左侧及下方大片区域为下一页，右侧为上一页
            if x < 0.35 { return .nextPage }
            if x > 0.70 { return .previousPage }
            return y > 0.75 ? .nextPage : .previousPage

        case .leftHandedLTR:
            // 美漫左翻：右侧及下方大片区域为下一页，左侧为上一页
            if x > 0.65 { return .nextPage }
            if x < 0.30 { return .previousPage }
            return y > 0.75 ? .nextPage : .previousPage

        case .edgeOnly:
            let isRTL = (direction == .rtl)
            if x < 0.30 { return isRTL ? .nextPage : .previousPage }
            if x > 0.70 { return isRTL ? .previousPage : .nextPage }
            return .toggleHUD

        case .verticalWebtoon:
            if y < 0.25 { return .previousPage }
            if y > 0.75 { return .nextPage }
            return .toggleHUD
        }
    }
}

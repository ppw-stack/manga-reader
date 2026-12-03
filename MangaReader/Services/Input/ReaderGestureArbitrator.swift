import CoreGraphics
import Foundation

/// 长按手势三路隔离仲裁结果（SPEC v1.3 §2.1.3）
public enum ReaderLongPressMode: Equatable, Sendable {
    /// 实况文本模式：完全让渡给 VisionKit ImageAnalysisInteraction
    case liveText
    /// AI 超分抽屉展开且已开启超分：按住对比原图
    case aiOriginalCompare
    /// 正常纯净阅读态：长按 0.35s 触发局部放大镜（Loupe）
    case loupe
    /// HUD 展开 / 触控锁定时禁用
    case disabled
}

/// 缩放态下热区单击仲裁结果（SPEC v1.3 §2.1.1）
public enum ZoomedTapBehavior: Equatable, Sendable {
    /// 常规翻页 / 唤起 HUD
    case normalTapZone
    /// 缩放态（zoomScale > 1.0）下，边缘点击执行平滑平移，中央点击仍可唤起 HUD
    case panToward(dx: CGFloat)
}

/// 跨卷阻尼拉动判定结果（SPEC v1.3 §2.3）
public enum CrossVolumePullState: Equatable, Sendable {
    case idle
    /// 正在拉动，未越过 80pt 阈值
    case pulling(progress: CGFloat, direction: CrossVolumeDirection)
    /// 已越过 80pt 阈值，松手触发切卷
    case readyToSwitch(direction: CrossVolumeDirection)
    /// 已是首卷 / 末卷，无相邻卷可切
    case atBoundary(direction: CrossVolumeDirection)
}

public enum CrossVolumeDirection: Equatable, Sendable {
    case nextVolume
    case previousVolume
}

/// 阅读器手势优先级仲裁器（SPEC v1.3 §2.1 & §2.3）
public enum ReaderGestureArbitrator {
    /// 缩放态画布边缘继续拉动触发翻页的阈值（48pt）
    public static let zoomedEdgeOverdragThreshold: CGFloat = 48.0
    /// 双指捏合磁吸回 1.0x 的区间
    public static let zoomSnapRange: ClosedRange<CGFloat> = 0.95...1.05
    /// 双击放大目标倍率
    public static let doubleTapZoomScale: CGFloat = 2.2
    /// 跨卷阻尼拉动触发切换阈值（80pt）
    public static let crossVolumeThreshold: CGFloat = 80.0
    /// 顶部栏下拉收起阅读器阈值（72pt）
    public static let topBarDismissPullThreshold: CGFloat = 72.0

    /// 判定当前是否处于放大态（严禁普通单指滑动直接翻页）
    public static func isZoomed(_ zoomScale: CGFloat) -> Bool {
        zoomScale > 1.02
    }

    /// 捏合结束磁吸判定：若落在 0.95x ~ 1.05x 则吸附回 1.0x 并返回 true（触发 .selection 触觉）
    public static func snappedZoomScale(for scale: CGFloat) -> (scale: CGFloat, didSnap: Bool) {
        if zoomSnapRange.contains(scale) && abs(scale - 1.0) > 0.001 {
            return (1.0, true)
        }
        if zoomSnapRange.contains(scale) {
            return (1.0, false)
        }
        return (scale, false)
    }

    /// 放大态边缘过度拖拽翻页判定
    /// - Parameters:
    ///   - overdragDistance: 画布已触达边缘后继续向翻页方向拖动的绝对距离（pt）
    ///   - isAtEdge: 当前滚动视图是否已抵达对应侧边界
    public static func shouldTurnPageOnZoomedOverdrag(
        overdragDistance: CGFloat,
        isAtEdge: Bool
    ) -> Bool {
        isAtEdge && overdragDistance > zoomedEdgeOverdragThreshold
    }

    /// 放大态热区单击仲裁：中央仍按常规唤起 HUD，左右边缘改为小幅平移
    public static func resolveTapBehavior(
        zoomScale: CGFloat,
        normalizedX: CGFloat,
        viewportWidth: CGFloat
    ) -> ZoomedTapBehavior {
        guard isZoomed(zoomScale) else {
            return .normalTapZone
        }
        let clampedX = min(max(normalizedX, 0), 1)
        let step = max(80, viewportWidth * 0.55)
        if clampedX < 0.30 {
            return .panToward(dx: -step)
        } else if clampedX > 0.70 {
            return .panToward(dx: step)
        }
        return .normalTapZone
    }

    /// 长按三路隔离仲裁（SPEC v1.3 §2.1.3）
    public static func resolveLongPressMode(
        isTouchLocked: Bool,
        isLiveTextEnabled: Bool,
        isAIDrawerExpanded: Bool,
        isAISuperResEnabled: Bool,
        isOverlayHidden: Bool
    ) -> ReaderLongPressMode {
        guard !isTouchLocked else { return .disabled }
        if isLiveTextEnabled {
            return .liveText
        }
        if isAIDrawerExpanded && isAISuperResEnabled {
            return .aiOriginalCompare
        }
        if isOverlayHidden {
            return .loupe
        }
        return .disabled
    }

    /// 跨卷阻尼拉动状态计算（SPEC v1.3 §2.3）
    public static func evaluateCrossVolumePull(
        pullDistance: CGFloat,
        direction: CrossVolumeDirection,
        hasTargetVolume: Bool
    ) -> CrossVolumePullState {
        guard pullDistance > 8 else { return .idle }
        guard hasTargetVolume else {
            return .atBoundary(direction: direction)
        }
        if pullDistance > crossVolumeThreshold {
            return .readyToSwitch(direction: direction)
        }
        let progress = min(max(pullDistance / crossVolumeThreshold, 0), 1)
        return .pulling(progress: progress, direction: direction)
    }
}

import SwiftUI

/// RTL / LTR 双向变速精调进度条（SPEC §5.2 & v1.3 §2.2）
/// 日漫 RTL 模式下：左端为总页数 (186)，右端为起始页 (1)；
/// 支持垂直偏移 Δy 变速精调（1.0x / 0.5x / 0.25x）、起始页锚点圆点、滑过书签页 .selection 触觉反馈。
struct RTLProgressSlider: View {
    @Binding var currentPage: Int
    let totalPages: Int
    let isRTL: Bool
    var bookmarkedPages: Set<Int> = []
    var onScrubbingChanged: ((Bool) -> Void)? = nil
    /// 拖拽结束后回调 (起始页, 落点页)，供阅读器判定是否展示「返回 P.xxx」撤销胶囊
    var onScrubEnded: ((_ originPage: Int, _ finalPage: Int) -> Void)? = nil

    @State private var isDragging = false
    @State private var engine = ReaderScrubberEngine()
    @State private var bookmarkHapticToken = 0
    @State private var lastHapticPage: Int?

    private var clampedTotal: Int { max(1, totalPages) }

    private func normalizedRatio(for page: Int) -> CGFloat {
        guard clampedTotal > 1 else { return 1 }
        return CGFloat(min(max(page, 1), clampedTotal) - 1) / CGFloat(clampedTotal - 1)
    }

    private var progress: CGFloat {
        normalizedRatio(for: currentPage)
    }

    var body: some View {
        VStack(spacing: 8) {
            if isDragging {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text("P.\(currentPage) / \(clampedTotal)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.readerTextPrimary)

                        if let badge = engine.speedTier.badgeLabel {
                            Text(badge)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(ThemeTokens.readerAccentBlue)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ThemeTokens.readerDrawerSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))

                    if engine.speedTier == .normal {
                        Text("向上滑动精准调页")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(ThemeTokens.readerTextSecondary.opacity(0.85))
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            HStack(spacing: 12) {
                Text(isRTL ? "\(clampedTotal)" : "1")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.readerTextSecondary)
                    .fixedSize(horizontal: true, vertical: false)

                GeometryReader { geo in
                    let trackWidth = max(1, geo.size.width)
                    let thumbSize: CGFloat = isDragging ? 20 : 16
                    let fillWidth = trackWidth * progress
                    // 零间隙对齐：RTL 下滑块中心恰好位于 (trackWidth - fillWidth)
                    let thumbCenterX = isRTL ? (trackWidth - fillWidth) : fillWidth

                    ZStack(alignment: isRTL ? .trailing : .leading) {
                        Capsule()
                            .fill(.white.opacity(0.22))
                            .frame(height: 4)

                        Capsule()
                            .fill(ThemeTokens.readerAccentBlue)
                            .frame(width: fillWidth, height: 4)

                        // 书签小刻度点
                        ForEach(Array(bookmarkedPages), id: \.self) { page in
                            let ratio = normalizedRatio(for: page)
                            let x = isRTL ? (trackWidth * (1 - ratio)) : (trackWidth * ratio)
                            Circle()
                                .fill(Color.orange.opacity(0.9))
                                .frame(width: 5, height: 5)
                                .position(x: min(max(x, 2), trackWidth - 2), y: geo.size.height / 2)
                        }

                        // 拖拽起始原页锚点（半透明白圆点，SPEC v1.3 §2.2）
                        if isDragging {
                            let originRatio = normalizedRatio(for: engine.originPage)
                            let originX = isRTL ? (trackWidth * (1 - originRatio)) : (trackWidth * originRatio)
                            Circle()
                                .fill(.white.opacity(0.55))
                                .frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 1))
                                .position(x: min(max(originX, 4), trackWidth - 4), y: geo.size.height / 2)
                        }

                        Circle()
                            .fill(.white)
                            .frame(width: thumbSize, height: thumbSize)
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                            .position(x: min(max(thumbCenterX, 0), trackWidth), y: geo.size.height / 2)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !isDragging {
                                    isDragging = true
                                    lastHapticPage = currentPage
                                    // 首次落指：先对齐手指 X，再记录原页锚点以便撤销
                                    let original = currentPage
                                    let tapRatio = min(max(value.location.x / trackWidth, 0), 1)
                                    let logicalTapRatio = isRTL ? (1 - tapRatio) : tapRatio
                                    let initialTarget = Int((logicalTapRatio * CGFloat(clampedTotal - 1)).rounded()) + 1
                                    engine.begin(currentPage: original, startX: value.location.x, totalPages: clampedTotal)
                                    // 若手指直接点在轨道远处，同步跳至落指页，同时保留 original 作为撤销锚点
                                    if abs(value.translation.width) < 1 && abs(value.translation.height) < 1 {
                                        currentPage = min(max(initialTarget, 1), clampedTotal)
                                        // 同步 fractionalPage 以从此点继续变速精调
                                        var synced = ReaderScrubberEngine()
                                        synced.begin(currentPage: currentPage, startX: value.location.x, totalPages: clampedTotal)
                                        // 保留真实原页以便松手撤销
                                        engine = synced
                                        originPageOverride = original
                                    } else {
                                        originPageOverride = nil
                                    }
                                    onScrubbingChanged?(true)
                                } else {
                                    let target = engine.update(
                                        currentX: value.location.x,
                                        verticalOffset: value.translation.height,
                                        trackWidth: trackWidth,
                                        totalPages: clampedTotal,
                                        isRTL: isRTL
                                    )
                                    if target != currentPage {
                                        currentPage = target
                                        if bookmarkedPages.contains(target), lastHapticPage != target {
                                            lastHapticPage = target
                                            bookmarkHapticToken += 1
                                        }
                                    }
                                }
                            }
                            .onEnded { _ in
                                let origin = originPageOverride ?? engine.originPage
                                _ = engine.end(finalPage: currentPage)
                                originPageOverride = nil
                                isDragging = false
                                onScrubbingChanged?(false)
                                onScrubEnded?(origin, currentPage)
                            }
                    )
                }
                .frame(height: 28)

                Text(isRTL ? "1" : "\(clampedTotal)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.readerTextSecondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .animation(.easeOut(duration: 0.12), value: isDragging)
        .sensoryFeedback(.selection, trigger: bookmarkHapticToken)
    }

    @State private var originPageOverride: Int?
}

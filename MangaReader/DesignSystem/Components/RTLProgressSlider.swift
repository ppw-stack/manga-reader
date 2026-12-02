import SwiftUI

/// RTL / LTR 双向进度条（SPEC §5.2）
/// 日漫 RTL 模式下：左端为总页数 (186)，右端为起始页 (1)；
/// 蓝色填充条严格锚定右边缘向左延伸，滑块中心与蓝条左端零间隙对齐。
struct RTLProgressSlider: View {
    @Binding var currentPage: Int
    let totalPages: Int
    let isRTL: Bool
    var onScrubbingChanged: ((Bool) -> Void)? = nil

    @State private var isDragging = false

    private var clampedTotal: Int { max(1, totalPages) }
    private var progress: CGFloat {
        guard clampedTotal > 1 else { return 1 }
        return CGFloat(min(max(currentPage, 1), clampedTotal) - 1) / CGFloat(clampedTotal - 1)
    }

    var body: some View {
        VStack(spacing: 8) {
            if isDragging {
                Text("P.\(currentPage) / \(clampedTotal)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.readerTextPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ThemeTokens.readerDrawerSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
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
                                    onScrubbingChanged?(true)
                                }
                                let ratio = min(max(value.location.x / trackWidth, 0), 1)
                                let logicalRatio = isRTL ? (1 - ratio) : ratio
                                let target = Int((logicalRatio * CGFloat(clampedTotal - 1)).rounded()) + 1
                                currentPage = min(max(target, 1), clampedTotal)
                            }
                            .onEnded { _ in
                                isDragging = false
                                onScrubbingChanged?(false)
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
    }
}

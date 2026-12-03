import SwiftUI

/// 跨卷阻尼拉动边缘过渡提示面板（SPEC v1.3 §2.3）
struct CrossVolumePullIndicator: View {
    let state: CrossVolumePullState
    let targetVolumeTitle: String?
    /// 指示面板停靠侧（RTL 下一卷在左侧、LTR 下一卷在右侧）
    let edge: HorizontalEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .pulling(let progress, let direction):
            panel(
                icon: iconName(for: direction, ready: false),
                title: pullingTitle(for: direction),
                subtitle: targetVolumeTitle,
                progress: progress,
                isReady: false
            )
        case .readyToSwitch(let direction):
            panel(
                icon: iconName(for: direction, ready: true),
                title: direction == .nextVolume ? "松手切换至下一卷" : "松手返回上一卷",
                subtitle: targetVolumeTitle,
                progress: 1.0,
                isReady: true
            )
        case .atBoundary(let direction):
            panel(
                icon: "checkmark.circle",
                title: direction == .nextVolume ? "已是最新一卷" : "已是第一卷",
                subtitle: nil,
                progress: 0.4,
                isReady: false
            )
        }
    }

    @ViewBuilder
    private func panel(
        icon: String,
        title: String,
        subtitle: String?,
        progress: CGFloat,
        isReady: Bool
    ) -> some View {
        HStack {
            if edge == .trailing { Spacer() }

            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isReady ? ThemeTokens.readerAccentBlue : .white.opacity(0.85))
                    .scaleEffect(isReady && !reduceMotion ? 1.12 : 1.0)

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }

                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(width: 48, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(isReady ? ThemeTokens.readerAccentBlue : .white.opacity(0.85))
                            .frame(width: 48 * min(max(progress, 0), 1), height: 3)
                    }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: 164)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isReady ? ThemeTokens.readerAccentBlue.opacity(0.75) : .white.opacity(0.18), lineWidth: 1)
            )
            .padding(.horizontal, 16)

            if edge == .leading { Spacer() }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.2), value: isReady)
    }

    private func pullingTitle(for direction: CrossVolumeDirection) -> String {
        switch direction {
        case .nextVolume:
            return "继续拉动进入下一卷"
        case .previousVolume:
            return "继续拉动返回上一卷"
        }
    }

    private func iconName(for direction: CrossVolumeDirection, ready: Bool) -> String {
        if ready {
            return "arrow.right.circle.fill"
        }
        switch (edge, direction) {
        case (.leading, _):
            return "chevron.right.2"
        case (.trailing, _):
            return "chevron.left.2"
        }
    }
}

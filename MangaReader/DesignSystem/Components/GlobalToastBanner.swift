import Foundation
import Observation
import SwiftUI

/// 全局轻量级悬浮提示（SPEC v1.3 §4.2：下载就绪 4 秒自动消失且可点击直达阅读）
struct GlobalToastMessage: Identifiable, Equatable {
    let id = UUID()
    let icon: String
    let title: String
    let actionLabel: String?
    let onTap: (() -> Void)?

    static func == (lhs: GlobalToastMessage, rhs: GlobalToastMessage) -> Bool {
        lhs.id == rhs.id
    }
}

@MainActor
@Observable
final class GlobalToastCenter {
    static let shared = GlobalToastCenter()

    private(set) var currentToast: GlobalToastMessage?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(
        icon: String = "checkmark.circle.fill",
        title: String,
        actionLabel: String? = nil,
        duration: TimeInterval = 4.0,
        onTap: (() -> Void)? = nil
    ) {
        dismissTask?.cancel()
        let toast = GlobalToastMessage(
            icon: icon,
            title: title,
            actionLabel: actionLabel,
            onTap: onTap
        )
        currentToast = toast
        let toastID = toast.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            if self?.currentToast?.id == toastID {
                self?.currentToast = nil
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        currentToast = nil
    }
}

struct GlobalToastBannerOverlay: View {
    @State private var center = GlobalToastCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let toast = center.currentToast {
                Button {
                    let action = toast.onTap
                    center.dismiss()
                    action?()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: toast.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(ThemeTokens.accentPrimary)

                        Text(toast.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if let actionLabel = toast.actionLabel {
                            Text("· \(actionLabel)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ThemeTokens.accentPrimary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.horizontal, 16)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .top).combined(with: .opacity)
                )
            }
            Spacer()
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.28), value: center.currentToast?.id)
    }
}

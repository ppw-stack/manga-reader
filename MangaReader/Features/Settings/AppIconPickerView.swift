import SwiftUI
import UIKit

private enum TakaAppIcon: String, CaseIterable, Identifiable {
    case ink
    case paper
    case sapphire

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ink: return "墨黑经典"
        case .paper: return "和纸浅白"
        case .sapphire: return "深海玻璃蓝"
        }
    }

    var subtitle: String {
        switch self {
        case .ink: return "Ink · 默认折纸鹰"
        case .paper: return "Paper · 明亮和纸质感"
        case .sapphire: return "Sapphire · 深海玻璃光泽"
        }
    }

    var previewName: String {
        switch self {
        case .ink: return "IconPreviewInk"
        case .paper: return "IconPreviewPaper"
        case .sapphire: return "IconPreviewSapphire"
        }
    }

    var alternateIconName: String? {
        switch self {
        case .ink: return nil
        case .paper: return "AppIconPaper"
        case .sapphire: return "AppIconSapphire"
        }
    }

    static func current(alternateIconName: String?) -> TakaAppIcon {
        allCases.first { $0.alternateIconName == alternateIconName } ?? .ink
    }
}

struct AppIconPickerView: View {
    @State private var selectedIcon: TakaAppIcon = .ink
    @State private var pendingIcon: TakaAppIcon?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                ForEach(TakaAppIcon.allCases) { icon in
                    Button {
                        Task { await switchIcon(to: icon) }
                    } label: {
                        iconRow(icon)
                    }
                    .buttonStyle(.plain)
                    .disabled(pendingIcon != nil)
                    .accessibilityLabel(icon.title)
                    .accessibilityHint("双击切换桌面应用图标")
                    .accessibilityAddTraits(selectedIcon == icon ? .isSelected : [])
                }
            } footer: {
                Text("图标切换由 iOS 管理。系统可能显示一次确认提示；切换失败时，当前图标与书库数据均不受影响。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle("应用图标")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refreshSelection)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshSelection()
        }
        .alert("无法切换应用图标", isPresented: errorAlertPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请稍后重试。")
        }
    }

    private func iconRow(_ icon: TakaAppIcon) -> some View {
        HStack(spacing: 14) {
            Image(icon.previewName)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(ThemeTokens.borderSubtle, lineWidth: 0.5)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(icon.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text(icon.subtitle)
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }

            Spacer()

            if pendingIcon == icon {
                ProgressView()
            } else if selectedIcon == icon {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(ThemeTokens.accentPrimary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var errorAlertPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { isPresented in
                if !isPresented { errorMessage = nil }
            }
        )
    }

    @MainActor
    private func refreshSelection() {
        selectedIcon = .current(alternateIconName: UIApplication.shared.alternateIconName)
    }

    @MainActor
    private func switchIcon(to icon: TakaAppIcon) async {
        guard pendingIcon == nil, icon != selectedIcon else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            errorMessage = "当前设备或构建环境不支持备用应用图标。"
            return
        }

        pendingIcon = icon
        defer { pendingIcon = nil }

        do {
            try await UIApplication.shared.setAlternateIconName(icon.alternateIconName)
            refreshSelection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        AppIconPickerView()
    }
}

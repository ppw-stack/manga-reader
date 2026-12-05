import SwiftUI

/// A non-destructive startup failure state. The original SwiftData store is
/// deliberately left untouched so an upgrade or transient error cannot erase it.
struct ModelContainerFailureView: View {
    let errorDescription: String

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 52, weight: .medium))
                .foregroundStyle(ThemeTokens.statusWarning)

            VStack(spacing: 8) {
                Text("Taka 暂时无法打开本地书库")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("原始书库文件未被删除或重置。请重启 App 后重试；若问题持续，请保留错误信息并联系开发者。")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .multilineTextAlignment(.center)
            }

            Text("请勿卸载 App，以免系统同时删除其本地数据。")
                .font(.callout.weight(.semibold))
                .foregroundStyle(ThemeTokens.textPrimary)
                .multilineTextAlignment(.center)

            Text(errorDescription)
                .font(.caption.monospaced())
                .foregroundStyle(ThemeTokens.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ThemeTokens.surfaceCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
    }
}

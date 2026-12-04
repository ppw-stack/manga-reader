import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 通用胶囊标签（带防折行保护）
struct PillBadge: View {
    let text: String
    var foreground: Color = ThemeTokens.accentPrimary
    var background: Color = ThemeTokens.accentPrimary.opacity(0.12)
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(background, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 离线缓存状态图标（与“已读”状态彻底解耦，SPEC §3.3）
struct VolumeCacheStatusIcon: View {
    let state: VolumeCacheState

    var body: some View {
        switch state {
        case .cachedLocally:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(ThemeTokens.accentPrimary)
                .accessibilityLabel("已离线缓存")
        case .streamingCloud:
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 17))
                .foregroundStyle(Color(hex: 0x9CA3AF))
                .accessibilityLabel("云端流式直读")
        case .downloadRequired:
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 18))
                .foregroundStyle(ThemeTokens.statusWarning)
                .accessibilityLabel("需下载后解压")
        }
    }
}

/// 2:3 漫画封面视图（支持加载 Bundle 内置零版权演示图、本地缓存图或优雅占位图）
struct ComicCoverView: View {
    let coverPath: String?
    let title: String
    var cornerRadius: CGFloat = ThemeTokens.coverRadius
    var formatBadge: String? = nil
    var progress: Double? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                coverImage
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()

                // 右上角半透明格式/云端角标
                if let formatBadge {
                    VStack {
                        HStack {
                            Spacer()
                            Text(formatBadge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(.black.opacity(0.58), in: Capsule())
                                .padding(6)
                        }
                        Spacer()
                    }
                }

                // 底部贴边 3pt 蓝色进度条
                if let progress, progress > 0 {
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(.black.opacity(0.35))
                        Rectangle()
                            .fill(ThemeTokens.accentPrimary)
                            .frame(width: proxy.size.width * min(max(progress, 0), 1))
                    }
                    .frame(height: ThemeTokens.progressBarHeight)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ThemeTokens.borderSubtle.opacity(0.8), lineWidth: 0.75)
            )
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
    }

    @ViewBuilder
    private var coverImage: some View {
        #if canImport(UIKit)
        if let image = Self.loadUIImage(from: coverPath) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            placeholder
        }
        #else
        placeholder
        #endif
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x1E293B), Color(hex: 0x334155)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 6) {
                Image(systemName: "book.closed.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.6))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
            }
        }
    }

    #if canImport(UIKit)
    static func loadUIImage(from path: String?) -> UIImage? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("bundle://") {
            let fileName = String(path.dropFirst("bundle://".count))
            let ns = fileName as NSString
            if let url = Bundle.main.url(
                forResource: ns.deletingPathExtension,
                withExtension: ns.pathExtension,
                subdirectory: "SampleCovers"
            ) {
                return UIImage(contentsOfFile: url.path)
            }
            if let url = Bundle.main.url(
                forResource: ns.deletingPathExtension,
                withExtension: ns.pathExtension
            ) {
                return UIImage(contentsOfFile: url.path)
            }
            return nil
        }
        if let resolvedURL = StorageManager.shared.resolveThumbnailURL(for: path) {
            return UIImage(contentsOfFile: resolvedURL.path)
        }
        return nil
    }
    #endif
}

/// 浅色主界面白色卡片修饰符
struct LightSurfaceCardModifier: ViewModifier {
    var cornerRadius: CGFloat = ThemeTokens.cardRadius

    func body(content: Content) -> some View {
        content
            .background(ThemeTokens.surfaceCard, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ThemeTokens.borderSubtle, lineWidth: 1)
            )
    }
}

extension View {
    func lightSurfaceCard(cornerRadius: CGFloat = ThemeTokens.cardRadius) -> some View {
        modifier(LightSurfaceCardModifier(cornerRadius: cornerRadius))
    }
}

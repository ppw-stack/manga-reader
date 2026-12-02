import SwiftUI

/// 设计系统与视觉 Token（浅色主界面 + 深色阅读器 HUD）
/// 严格对齐 docs/spec.md §3
enum ThemeTokens {
    // MARK: - 3.1 浅色主界面 Token
    static let canvasBase = Color(hex: 0xF2F2F7)
    static let surfaceCard = Color(hex: 0xFFFFFF)
    static let borderSubtle = Color(hex: 0xE5E7EB)
    static let textPrimary = Color(hex: 0x111827)
    static let textSecondary = Color(hex: 0x6B7280)
    static let textMuted = Color(hex: 0x8E8E93)
    static let accentPrimary = Color(hex: 0x007AFF)
    static let statusSuccess = Color(hex: 0x34C759)
    static let statusWarning = Color(hex: 0xFF9500)

    // MARK: - 3.2 深色阅读器 HUD Token
    static let readerCanvasOLED = Color(hex: 0x000000)
    static let readerCanvasEyeCare = Color(hex: 0x1E1F22)
    static let readerCanvasPaper = Color(hex: 0xF7F7F7)
    static let readerHudSurface = Color(red: 28/255, green: 30/255, blue: 36/255, opacity: 0.85)
    static let readerDrawerSurface = Color(red: 28/255, green: 30/255, blue: 36/255, opacity: 0.92)
    static let readerTextPrimary = Color(hex: 0xF5F7FA)
    static let readerTextSecondary = Color(hex: 0x9CA3AF)
    static let readerAccentBlue = Color(hex: 0x0A84FF)
    static let readerAccentAI = Color(hex: 0x7C3AED)
    static let readerAccentAILight = Color(hex: 0x8B5CF6)

    // MARK: - 圆角规范
    static let coverRadius: CGFloat = 12
    static let listThumbRadius: CGFloat = 6
    static let cardRadius: CGFloat = 14
    static let drawerTopRadius: CGFloat = 24
    static let progressBarHeight: CGFloat = 3

    // MARK: - 间距规范
    static let screenHorizontalPadding: CGFloat = 16
    static let gridGutterPhone: CGFloat = 12
    static let gridGutterPad: CGFloat = 16

    static func readerCanvasColor(for theme: ReaderCanvasTheme) -> Color {
        switch theme {
        case .oledBlack: return readerCanvasOLED
        case .eyeCareGray: return readerCanvasEyeCare
        case .paperWhite: return readerCanvasPaper
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

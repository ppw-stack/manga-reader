import Foundation
import Observation

public enum ReaderLayoutMode: String, Codable, CaseIterable, Sendable {
    case singlePage
    case doublePage
    case webtoon

    public var title: String {
        switch self {
        case .singlePage: return "单页 (RTL)"
        case .doublePage: return "跨页双页"
        case .webtoon: return "条漫瀑布流"
        }
    }
}

public enum ReaderCanvasTheme: String, Codable, CaseIterable, Sendable {
    case oledBlack
    case eyeCareGray
    case paperWhite

    public var title: String {
        switch self {
        case .oledBlack: return "OLED 纯黑"
        case .eyeCareGray: return "护眼灰"
        case .paperWhite: return "浅白"
        }
    }
}

public enum AISuperResStrength: String, Codable, CaseIterable, Sendable {
    case light
    case standard
    case strong

    public var title: String {
        switch self {
        case .light: return "轻度"
        case .standard: return "标准"
        case .strong: return "强力"
        }
    }
}

public enum TapZonePreset: String, Codable, CaseIterable, Sendable {
    case rightHandedRTL
    case leftHandedLTR
    case edgeOnly
    case verticalWebtoon

    public var title: String {
        switch self {
        case .rightHandedRTL: return "日漫右翻单手热区"
        case .leftHandedLTR: return "美漫左翻单手热区"
        case .edgeOnly: return "边缘轻触翻页"
        case .verticalWebtoon: return "条漫上下滚动热区"
        }
    }
}

public enum CBRImportPreference: String, Codable, CaseIterable, Sendable {
    case askEveryTime
    case repackageToCBZ
    case keepOriginal
}

@Observable
public final class ReaderSettings {
    // 阅读模式
    public var layoutMode: ReaderLayoutMode = .singlePage
    public var readingDirection: ReadingDirection = .rtl
    public var doublePageCoverOffset: Int = 0 // 0, +1, -1
    public var doublePageGutterSpacing: Double = 0 // 0 = 无缝拼接, 8 = 模拟书脊微距

    // 去白边
    public var autoCropBorders: Bool = false
    public var cropTolerance: Double = 0.08 // 0.02 ... 0.25

    // 端侧 Core ML 超分 (SPEC §5.2 & §7.5)
    public var aiSuperResEnabled: Bool = false
    public var aiStrength: AISuperResStrength = .standard
    public var preserveScreentone: Bool = true // 开启时 1× 增强，关闭时 2× 超分

    // 自动滚动
    public var autoScrollActive: Bool = false
    public var autoScrollSpeed: Double = 1.0 // 0.3 ... 3.0
    public var sleepTimerMinutes: Int = 0 // 0 = 关闭, 15, 30, 60

    // 更多设置 & 全局偏好
    public var canvasTheme: ReaderCanvasTheme = .oledBlack
    public var keepScreenAwake: Bool = true
    public var orientationLocked: Bool = false
    public var tapZonePreset: TapZonePreset = .rightHandedRTL
    public static let autoScrapeDefaultsKey = "com.mangareader.autoScrapeMetadata"

    public var twoLineTitlesOnBookshelf: Bool = true
    public var autoScrapeMetadata: Bool = UserDefaults.standard.object(forKey: ReaderSettings.autoScrapeDefaultsKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoScrapeMetadata, forKey: Self.autoScrapeDefaultsKey)
        }
    }
    public var icloudSyncEnabled: Bool = true
    public var faceIDVaultEnabled: Bool = true
    public var incognitoMode: Bool = false
    public var backgroundPrivacyBlur: Bool = true
    public var cbrImportPreference: CBRImportPreference = .askEveryTime

    public init() {}

    /// AI 角标动态联动 (SPEC §5.2)
    public var aiOverlayBadgeText: String? {
        guard aiSuperResEnabled else { return nil }
        return preserveScreentone ? "REAL-CUGAN 1× 增强" : "REAL-CUGAN 2× 超分"
    }
}

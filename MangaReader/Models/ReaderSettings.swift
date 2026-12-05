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

public enum PageTransitionStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case slide
    case none
    case pageCurl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .slide: return "平滑滑动"
        case .none: return "无动画"
        case .pageCurl: return "拟真卷页"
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
    public static let autoScrapeDefaultsKey = "com.mangareader.autoScrapeMetadata"

    // 保留历史 `com.mangareader.*` 键前缀以保证老用户 UserDefaults 偏好兼容（App Bundle ID 为 `com.ppwstack.mangareader`）
    private enum Keys {
        static let layoutMode = "com.mangareader.settings.layoutMode"
        static let readingDirection = "com.mangareader.settings.readingDirection"
        static let doublePageCoverOffset = "com.mangareader.settings.doublePageCoverOffset"
        static let doublePageGutterSpacing = "com.mangareader.settings.doublePageGutterSpacing"
        static let autoCropBorders = "com.mangareader.settings.autoCropBorders"
        static let cropTolerance = "com.mangareader.settings.cropTolerance"
        static let aiSuperResEnabled = "com.mangareader.settings.aiSuperResEnabled"
        static let aiStrength = "com.mangareader.settings.aiStrength"
        static let preserveScreentone = "com.mangareader.settings.preserveScreentone"
        static let autoScrollSpeed = "com.mangareader.settings.autoScrollSpeed"
        static let canvasTheme = "com.mangareader.settings.canvasTheme"
        static let keepScreenAwake = "com.mangareader.settings.keepScreenAwake"
        static let orientationLocked = "com.mangareader.settings.orientationLocked"
        static let tapZonePreset = "com.mangareader.settings.tapZonePreset"
        static let twoLineTitlesOnBookshelf = "com.mangareader.settings.twoLineTitlesOnBookshelf"
        static let faceIDVaultEnabled = "com.mangareader.settings.faceIDVaultEnabled"
        static let incognitoMode = "com.mangareader.settings.incognitoMode"
        static let backgroundPrivacyBlur = "com.mangareader.settings.backgroundPrivacyBlur"
        static let cbrImportPreference = "com.mangareader.settings.cbrImportPreference"
        static let autoSplitWideSpreads = "com.mangareader.settings.autoSplitWideSpreads"
        static let pageTransitionStyle = "com.mangareader.settings.pageTransitionStyle"
    }

    @ObservationIgnored private let defaults: UserDefaults

    // 阅读模式
    public var layoutMode: ReaderLayoutMode {
        didSet { defaults.set(layoutMode.rawValue, forKey: Keys.layoutMode) }
    }
    public var readingDirection: ReadingDirection {
        didSet { defaults.set(readingDirection.rawValue, forKey: Keys.readingDirection) }
    }
    public var doublePageCoverOffset: Int { // 0, +1, -1
        didSet { defaults.set(doublePageCoverOffset, forKey: Keys.doublePageCoverOffset) }
    }
    public var doublePageGutterSpacing: Double { // 0 = 无缝拼接, 8 = 模拟书脊微距
        didSet { defaults.set(doublePageGutterSpacing, forKey: Keys.doublePageGutterSpacing) }
    }

    // 去白边
    public var autoCropBorders: Bool {
        didSet { defaults.set(autoCropBorders, forKey: Keys.autoCropBorders) }
    }
    public var cropTolerance: Double { // 0.02 ... 0.25
        didSet { defaults.set(cropTolerance, forKey: Keys.cropTolerance) }
    }

    // 端侧 Core ML 超分 (SPEC §5.2 & §7.5)
    public var aiSuperResEnabled: Bool {
        didSet { defaults.set(aiSuperResEnabled, forKey: Keys.aiSuperResEnabled) }
    }
    public var aiStrength: AISuperResStrength {
        didSet { defaults.set(aiStrength.rawValue, forKey: Keys.aiStrength) }
    }
    public var preserveScreentone: Bool { // 开启时 1× 增强，关闭时 2× 超分
        didSet { defaults.set(preserveScreentone, forKey: Keys.preserveScreentone) }
    }

    // 自动滚动（运行态开关与定时不持久化，速度持久化）
    public var autoScrollActive: Bool = false
    public var autoScrollSpeed: Double { // 0.3 ... 3.0
        didSet { defaults.set(autoScrollSpeed, forKey: Keys.autoScrollSpeed) }
    }
    public var sleepTimerMinutes: Int = 0 // 0 = 关闭, 15, 30, 60

    // 更多设置 & 全局偏好
    public var canvasTheme: ReaderCanvasTheme {
        didSet { defaults.set(canvasTheme.rawValue, forKey: Keys.canvasTheme) }
    }
    public var keepScreenAwake: Bool {
        didSet { defaults.set(keepScreenAwake, forKey: Keys.keepScreenAwake) }
    }
    public var orientationLocked: Bool {
        didSet { defaults.set(orientationLocked, forKey: Keys.orientationLocked) }
    }
    public var tapZonePreset: TapZonePreset {
        didSet { defaults.set(tapZonePreset.rawValue, forKey: Keys.tapZonePreset) }
    }
    public var twoLineTitlesOnBookshelf: Bool {
        didSet { defaults.set(twoLineTitlesOnBookshelf, forKey: Keys.twoLineTitlesOnBookshelf) }
    }
    public var autoScrapeMetadata: Bool {
        didSet { defaults.set(autoScrapeMetadata, forKey: Self.autoScrapeDefaultsKey) }
    }
    public var faceIDVaultEnabled: Bool {
        didSet { defaults.set(faceIDVaultEnabled, forKey: Keys.faceIDVaultEnabled) }
    }
    public var incognitoMode: Bool {
        didSet { defaults.set(incognitoMode, forKey: Keys.incognitoMode) }
    }
    public var backgroundPrivacyBlur: Bool {
        didSet { defaults.set(backgroundPrivacyBlur, forKey: Keys.backgroundPrivacyBlur) }
    }
    public var cbrImportPreference: CBRImportPreference {
        didSet { defaults.set(cbrImportPreference.rawValue, forKey: Keys.cbrImportPreference) }
    }
    public var autoSplitWideSpreads: Bool {
        didSet { defaults.set(autoSplitWideSpreads, forKey: Keys.autoSplitWideSpreads) }
    }
    public var pageTransitionStyle: PageTransitionStyle {
        didSet { defaults.set(pageTransitionStyle.rawValue, forKey: Keys.pageTransitionStyle) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.layoutMode = defaults.string(forKey: Keys.layoutMode)
            .flatMap(ReaderLayoutMode.init(rawValue:)) ?? .singlePage
        self.readingDirection = defaults.string(forKey: Keys.readingDirection)
            .flatMap(ReadingDirection.init(rawValue:)) ?? .rtl
        self.doublePageCoverOffset = defaults.object(forKey: Keys.doublePageCoverOffset) as? Int ?? 0
        self.doublePageGutterSpacing = defaults.object(forKey: Keys.doublePageGutterSpacing) as? Double ?? 0
        self.autoCropBorders = defaults.object(forKey: Keys.autoCropBorders) as? Bool ?? false
        self.cropTolerance = defaults.object(forKey: Keys.cropTolerance) as? Double ?? 0.08
        self.aiSuperResEnabled = defaults.object(forKey: Keys.aiSuperResEnabled) as? Bool ?? false
        self.aiStrength = defaults.string(forKey: Keys.aiStrength)
            .flatMap(AISuperResStrength.init(rawValue:)) ?? .standard
        self.preserveScreentone = defaults.object(forKey: Keys.preserveScreentone) as? Bool ?? true
        self.autoScrollSpeed = defaults.object(forKey: Keys.autoScrollSpeed) as? Double ?? 1.0
        self.canvasTheme = defaults.string(forKey: Keys.canvasTheme)
            .flatMap(ReaderCanvasTheme.init(rawValue:)) ?? .oledBlack
        self.keepScreenAwake = defaults.object(forKey: Keys.keepScreenAwake) as? Bool ?? true
        self.orientationLocked = defaults.object(forKey: Keys.orientationLocked) as? Bool ?? false
        self.tapZonePreset = defaults.string(forKey: Keys.tapZonePreset)
            .flatMap(TapZonePreset.init(rawValue:)) ?? .rightHandedRTL
        self.twoLineTitlesOnBookshelf = defaults.object(forKey: Keys.twoLineTitlesOnBookshelf) as? Bool ?? true
        self.autoScrapeMetadata = defaults.object(forKey: Self.autoScrapeDefaultsKey) as? Bool ?? true
        self.faceIDVaultEnabled = defaults.object(forKey: Keys.faceIDVaultEnabled) as? Bool ?? true
        self.incognitoMode = defaults.object(forKey: Keys.incognitoMode) as? Bool ?? false
        self.backgroundPrivacyBlur = defaults.object(forKey: Keys.backgroundPrivacyBlur) as? Bool ?? true
        self.cbrImportPreference = defaults.string(forKey: Keys.cbrImportPreference)
            .flatMap(CBRImportPreference.init(rawValue:)) ?? .askEveryTime
        self.autoSplitWideSpreads = defaults.object(forKey: Keys.autoSplitWideSpreads) as? Bool ?? true
        self.pageTransitionStyle = defaults.string(forKey: Keys.pageTransitionStyle)
            .flatMap(PageTransitionStyle.init(rawValue:)) ?? .slide
    }

    /// AI 角标动态联动 (SPEC §5.2)
    public var aiOverlayBadgeText: String? {
        guard aiSuperResEnabled else { return nil }
        return preserveScreentone ? "REAL-CUGAN 1× 增强" : "REAL-CUGAN 2× 超分"
    }
}

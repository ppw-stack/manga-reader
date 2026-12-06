import SwiftUI
import SwiftData

@main
struct MangaReaderApp: App {
    private enum ModelContainerState {
        case ready(ModelContainer)
        case failed(String)
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var readerSettings = ReaderSettings()
    private let modelContainerState: ModelContainerState

    init() {
        DiagnosticLogService.shared.installCrashHandler()
        let info = Bundle.main.infoDictionary
        let ver = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info?["CFBundleVersion"] as? String) ?? "?"
        AppLogger.info(.app, "Taka launched v\(ver) (\(build))")
        modelContainerState = Self.makeModelContainer()
    }

    private static func makeModelContainer() -> ModelContainerState {
        let schema = Schema([
            ComicSeries.self,
            ComicVolume.self,
            RemoteSource.self,
            ReadingSessionLog.self,
            SmartCollection.self,
            TrackingBinding.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return .ready(try ModelContainer(for: schema, configurations: [config]))
        } catch {
            // Never delete or replace the store: startup failures must leave the
            // original library available for diagnosis and a subsequent retry.
            AppLogger.error(.storage, "SwiftData container init failed; preserving existing store", error: error)
            AppLogger.shared.flush()
            return .failed(error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            switch modelContainerState {
            case .ready(let sharedModelContainer):
                ZStack {
                    MainTabView()
                        .environment(readerSettings)
                        // Bangumi / AniList OAuth 经 URL Scheme 唤起 App 时的回调入口
                        .onOpenURL { url in
                            Task { await TrackingAuthService.shared.handleIncomingCallback(url) }
                        }
                        .onAppear {
                            SampleLibrarySeeder.removeLegacyMockDataIfNeeded(context: sharedModelContainer.mainContext)
                            Self.repairSandboxPathsIfNeeded(context: sharedModelContainer.mainContext)
                        }

                    // 多任务后台防窥模糊遮罩 (SPEC §2.2 & §5.2)
                    if readerSettings.backgroundPrivacyBlur && scenePhase != .active {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .ignoresSafeArea()
                            .overlay {
                                VStack(spacing: 12) {
                                    Image(systemName: "lock.shield.fill")
                                        .font(.system(size: 40))
                                        .foregroundStyle(ThemeTokens.accentPrimary)
                                    Text("隐私保护中")
                                        .font(.headline)
                                        .foregroundStyle(ThemeTokens.textPrimary)
                                }
                            }
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: scenePhase)
                .modelContainer(sharedModelContainer)
            case .failed(let errorDescription):
                ModelContainerFailureView(errorDescription: errorDescription)
            }
        }
    }

    /// 启动时自动将存量 SwiftData 中的旧沙盒绝对路径（含已变更的容器 UUID）归一化为纯文件名 / 当前路径
    @MainActor
    private static func repairSandboxPathsIfNeeded(context: ModelContext) {
        var didModify = false
        if let allSeries = try? context.fetch(FetchDescriptor<ComicSeries>()) {
            for series in allSeries {
                guard let raw = series.coverCachePath,
                      raw.hasPrefix("/"),
                      let resolved = StorageManager.shared.resolveThumbnailURL(for: raw) else {
                    continue
                }
                series.coverCachePath = resolved.lastPathComponent
                didModify = true
            }
        }
        if let allVolumes = try? context.fetch(FetchDescriptor<ComicVolume>()) {
            for volume in allVolumes {
                guard let raw = volume.localCachePath,
                      raw.hasPrefix("/"),
                      !FileManager.default.fileExists(atPath: raw),
                      let resolved = volume.resolvedLocalCacheURL else {
                    continue
                }
                volume.localCachePath = resolved.path
                didModify = true
            }
        }
        if didModify {
            try? context.save()
        }
    }
}

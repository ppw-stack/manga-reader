import SwiftUI
import SwiftData

@main
struct MangaReaderApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var readerSettings = ReaderSettings()

    init() {
        DiagnosticLogService.shared.installCrashHandler()
        let info = Bundle.main.infoDictionary
        let ver = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info?["CFBundleVersion"] as? String) ?? "?"
        AppLogger.info(.app, "MangaReader launched v\(ver) (\(build))")
    }

    var sharedModelContainer: ModelContainer = {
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
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            AppLogger.error(.storage, "SwiftData container init failed; recreating clean store", error: error)
            // 开发阶段未正式发布：若本地库 Schema 冲突则自动重建干净容器
            try? FileManager.default.removeItem(at: config.url)
            do {
                return try ModelContainer(for: schema, configurations: [config])
            } catch {
                AppLogger.error(.storage, "SwiftData container recovery failed", error: error)
                AppLogger.shared.flush()
                fatalError("无法初始化 SwiftData 容器: \(error)")
            }
        }
    }()

    var body: some Scene {
        WindowGroup {
            ZStack {
                MainTabView()
                    .environment(readerSettings)
                    .onAppear {
                        SampleLibrarySeeder.removeLegacyMockDataIfNeeded(context: sharedModelContainer.mainContext)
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
        }
        .modelContainer(sharedModelContainer)
    }
}

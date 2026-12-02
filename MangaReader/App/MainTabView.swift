import SwiftUI

enum MainTab: Hashable {
    case bookshelf
    case remoteLibrary
    case settings
}

/// 3 Tab 根导航框架：书架 / 远程书库 / 设置，各自维护独立 NavigationStack (SPEC §5.1)
struct MainTabView: View {
    @State private var selectedTab: MainTab = .bookshelf
    @State private var activeReadingVolume: ComicVolume?

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                BookshelfView(
                    onOpenVolume: { volume in
                        activeReadingVolume = volume
                    },
                    onSwitchToRemoteLibrary: {
                        selectedTab = .remoteLibrary
                    }
                )
            }
            .tabItem {
                Label("书架", systemImage: "books.vertical")
            }
            .tag(MainTab.bookshelf)

            NavigationStack {
                RemoteLibraryView(
                    onOpenVolume: { volume in
                        activeReadingVolume = volume
                    }
                )
            }
            .tabItem {
                Label("远程书库", systemImage: "server.rack")
            }
            .tag(MainTab.remoteLibrary)

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("设置", systemImage: "slider.horizontal.3")
            }
            .tag(MainTab.settings)
        }
        .tint(ThemeTokens.accentPrimary)
        // 全屏阅读器必须从根视图通过 .fullScreenCover 弹出，彻底隐藏 TabBar (SPEC §5.1)
        .fullScreenCover(item: $activeReadingVolume) { volume in
            ImmersiveReaderView(volume: volume)
        }
    }
}

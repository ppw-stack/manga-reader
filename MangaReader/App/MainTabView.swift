import SwiftUI

enum MainTab: Hashable {
    case bookshelf
    case remoteLibrary
    case settings
}

/// 3 Tab 根导航框架：书架 / 远程书库 / 设置，各自维护独立 NavigationStack (SPEC §5.1 & v1.3 §3.3)
struct MainTabView: View {
    @State private var selectedTab: MainTab = .bookshelf
    @State private var activeReadingVolume: ComicVolume?
    @State private var bookshelfScrollToTopTrigger = 0
    @State private var remotePopToRootTrigger = 0
    @State private var remoteNavigationPath = NavigationPath()

    private var tabSelection: Binding<MainTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                if newTab == selectedTab {
                    // SPEC v1.3 §3.3：双击/重复点击已激活 Tab 触发回顶或退回远程源根目录
                    switch newTab {
                    case .bookshelf:
                        bookshelfScrollToTopTrigger += 1
                    case .remoteLibrary:
                        if !remoteNavigationPath.isEmpty {
                            remoteNavigationPath = NavigationPath()
                        }
                        remotePopToRootTrigger += 1
                    case .settings:
                        break
                    }
                } else {
                    selectedTab = newTab
                }
            }
        )
    }

    var body: some View {
        ZStack {
            TabView(selection: tabSelection) {
                NavigationStack {
                    BookshelfView(
                        onOpenVolume: { volume in
                            activeReadingVolume = volume
                        },
                        onSwitchToRemoteLibrary: {
                            selectedTab = .remoteLibrary
                        },
                        scrollToTopTrigger: bookshelfScrollToTopTrigger
                    )
                }
                .tabItem {
                    Label("书架", systemImage: "books.vertical")
                }
                .tag(MainTab.bookshelf)

                NavigationStack(path: $remoteNavigationPath) {
                    RemoteLibraryView(
                        onOpenVolume: { volume in
                            activeReadingVolume = volume
                        },
                        popToRootTrigger: remotePopToRootTrigger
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

            // SPEC v1.3 §4.2：全局非阻塞顶部悬浮 Toast（下载就绪可点击直达阅读）
            GlobalToastBannerOverlay()
        }
        // 全屏阅读器必须从根视图通过 .fullScreenCover 弹出，彻底隐藏 TabBar (SPEC §5.1)
        .fullScreenCover(item: $activeReadingVolume) { volume in
            ImmersiveReaderView(
                volume: volume,
                onSwitchVolume: { nextVolume in
                    activeReadingVolume = nextVolume
                }
            )
            .id(volume.id)
        }
    }
}

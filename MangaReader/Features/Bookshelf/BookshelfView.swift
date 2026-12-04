import SwiftUI
import SwiftData
import UniformTypeIdentifiers

enum BookshelfFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case reading = "阅读中"
    case collections = "合集"
    case local = "本地"
    case nasStreaming = "NAS 流式"

    var id: String { rawValue }
}

/// 01 书架主页（浅色极简风，支持网格/列表切换、筛选、继续阅读、导入与空状态）
struct BookshelfView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ReaderSettings.self) private var readerSettings
    @Namespace private var coverZoomNamespace

    @Query(sort: \ComicSeries.lastReadAt, order: .reverse)
    private var allSeries: [ComicSeries]

    @Query(sort: \SmartCollection.sortOrder)
    private var customSmartCollections: [SmartCollection]

    let onOpenVolume: (ComicVolume) -> Void
    let onSwitchToRemoteLibrary: () -> Void
    var scrollToTopTrigger: Int = 0

    @State private var selectedFilter: BookshelfFilter = .all
    @State private var isGridView = true
    @State private var isSearchActive = false
    @State private var searchText = ""
    @State private var showingPrivateVault = false
    @State private var showImportDialog = false
    @State private var showFileImporter = false
    @State private var showCreateSmartCollectionSheet = false
    @State private var activeSmartCollectionTitle: String?
    @State private var activeSmartCollectionRule: SmartCollectionRule?
    @State private var activeManualCollectionName: String?
    @State private var pendingCBRURL: URL?
    @State private var importErrorMessage: String?
    @State private var scanner = RemoteLibraryScanner.shared

    private var vaultScopedSeries: [ComicSeries] {
        allSeries.filter { $0.isPrivateVault == showingPrivateVault }
    }

    private var visibleSeries: [ComicSeries] {
        let base = vaultScopedSeries.filter { series in
            if !searchText.isEmpty {
                let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !series.title.localizedCaseInsensitiveContains(q)
                    && !series.author.localizedCaseInsensitiveContains(q) {
                    return false
                }
            }
            return true
        }

        switch selectedFilter {
        case .all:
            return base
        case .reading:
            return base.filter { $0.volumes.contains { $0.currentPage > 1 && !$0.isRead } }
        case .collections:
            if let rule = activeSmartCollectionRule {
                return SmartCollectionEvaluator.filter(seriesList: base, rule: rule)
            }
            if let manual = activeManualCollectionName {
                return base.filter { $0.collectionName == manual }
            }
            return base.filter { $0.collectionName != nil }
        case .local:
            return base.filter { $0.sourceType == .local }
        case .nasStreaming:
            return base.filter { $0.sourceType != .local }
        }
    }

    private var manualCollectionGroups: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for s in vaultScopedSeries {
            if let col = s.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !col.isEmpty {
                counts[col, default: 0] += 1
            }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var totalVolumesCount: Int {
        visibleSeries.reduce(0) { $0 + $1.volumes.count }
    }

    private var continueReadingPair: (ComicSeries, ComicVolume)? {
        for series in visibleSeries {
            if let vol = series.activeVolume, vol.currentPage > 1 || series.lastReadAt != nil {
                return (series, vol)
            }
        }
        return nil
    }

    private var gridColumns: [GridItem] {
        let count = horizontalSizeClass == .regular ? 5 : 3
        let spacing = horizontalSizeClass == .regular ? ThemeTokens.gridGutterPad : ThemeTokens.gridGutterPhone
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: count)
    }

    var body: some View {
        ZStack {
            ThemeTokens.canvasBase.ignoresSafeArea()

            if visibleSeries.isEmpty && searchText.isEmpty && selectedFilter == .all {
                emptyStateView
            } else if visibleSeries.isEmpty {
                filteredEmptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Color.clear
                                .frame(height: 0)
                                .id("bookshelf_top")

                            if scanner.isScanning {
                                HStack(spacing: 8) {
                                    ProgressView().scaleEffect(0.85)
                                    Text(scanner.statusText.isEmpty ? "正在同步远程书库..." : scanner.statusText)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(ThemeTokens.accentPrimary)
                                    Spacer()
                                }
                                .padding(12)
                                .lightSurfaceCard(cornerRadius: 12)
                            }

                            headerStatsRow
                            filterPillsBar

                            if let (series, volume) = continueReadingPair, selectedFilter == .all, searchText.isEmpty {
                                continueReadingCard(series: series, volume: volume)
                            }

                            if selectedFilter == .collections && activeSmartCollectionRule == nil && activeManualCollectionName == nil {
                                collectionsHubView
                            } else {
                                if selectedFilter == .collections {
                                    activeCollectionHeaderBar
                                }
                                if isGridView {
                                    bookshelfGrid
                                } else {
                                    bookshelfList
                                }
                            }
                        }
                        .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                        .padding(.bottom, 24)
                    }
                    .refreshable {
                        await scanner.scanAllConfiguredSources(context: modelContext)
                    }
                    .onChange(of: scrollToTopTrigger) { _, _ in
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.3)) {
                            proxy.scrollTo("bookshelf_top", anchor: .top)
                        }
                    }
                }
            }
        }
        .navigationTitle(showingPrivateVault ? "私密书架" : "书架")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    withAnimation { isSearchActive.toggle() }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                Button {
                    if showingPrivateVault {
                        withAnimation { showingPrivateVault = false }
                    } else if readerSettings.faceIDVaultEnabled {
                        Task {
                            let result = await BiometricAuthService.shared.authenticatePrivateVault()
                            if result == .authenticated || result == .unavailable {
                                await MainActor.run {
                                    withAnimation { showingPrivateVault = true }
                                }
                            }
                        }
                    } else {
                        withAnimation { showingPrivateVault = true }
                    }
                } label: {
                    Image(systemName: showingPrivateVault ? "lock.open.fill" : "lock.fill")
                        .foregroundStyle(showingPrivateVault ? ThemeTokens.accentPrimary : ThemeTokens.textPrimary)
                }

                NavigationLink {
                    ReadingStatsView()
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                Button {
                    withAnimation(.snappy) { isGridView.toggle() }
                } label: {
                    Image(systemName: isGridView ? "list.bullet" : "square.grid.2x2")
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                Button {
                    showImportDialog = true
                } label: {
                    Label("导入", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ThemeTokens.accentPrimary, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .searchable(text: $searchText, isPresented: $isSearchActive, prompt: "搜索书名或作者")
        .onChange(of: selectedFilter) { _, newFilter in
            if newFilter != .collections {
                activeSmartCollectionRule = nil
                activeSmartCollectionTitle = nil
                activeManualCollectionName = nil
            }
        }
        .sheet(isPresented: $showCreateSmartCollectionSheet) {
            CreateSmartCollectionSheet()
        }
        .confirmationDialog("导入漫画", isPresented: $showImportDialog, titleVisibility: .visible) {
            Button("从「文件」App 导入 (CBZ / CBR / ZIP / PDF)") {
                showFileImporter = true
            }
            Button("立即同步远程书库") {
                Task {
                    await scanner.scanAllConfiguredSources(context: modelContext)
                }
            }
            Button("前往远程书库 / Wi-Fi 传书") {
                onSwitchToRemoteLibrary()
            }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.zip, .pdf, .archive, .data],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .alert("检测到 RAR / CBR 压缩包", isPresented: Binding(
            get: { pendingCBRURL != nil },
            set: { if !$0 { pendingCBRURL = nil } }
        )) {
            Button("无损重打包为 CBZ（打开更快）") {
                if let url = pendingCBRURL {
                    performImport(url: url, repackageCBR: true)
                }
                pendingCBRURL = nil
            }
            Button("保留原格式导入") {
                if let url = pendingCBRURL {
                    performImport(url: url, repackageCBR: false)
                }
                pendingCBRURL = nil
            }
            Button("取消", role: .cancel) {
                pendingCBRURL = nil
            }
        } message: {
            Text("CBR 不支持随机跳页，转换为 CBZ 可获得更快的流式翻页体验。")
        }
        .alert("导入失败", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importErrorMessage ?? "")
        }
    }

    private var headerStatsRow: some View {
        Text("\(visibleSeries.count) 部作品 · \(totalVolumesCount) 本")
            .font(.system(size: 13, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(ThemeTokens.textSecondary)
    }

    private var filterPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BookshelfFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        withAnimation(.snappy) { selectedFilter = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : ThemeTokens.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? ThemeTokens.accentPrimary : ThemeTokens.surfaceCard,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected ? Color.clear : ThemeTokens.borderSubtle,
                                    lineWidth: 1
                                )
                            )
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func continueReadingCard(series: ComicSeries, volume: ComicVolume) -> some View {
        Button {
            onOpenVolume(volume)
        } label: {
            HStack(spacing: 14) {
                ComicCoverView(
                    coverPath: series.coverCachePath,
                    title: series.title,
                    cornerRadius: 8
                )
                .frame(width: 56)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        PillBadge(text: "继续阅读")
                        Text(series.sourceName)
                            .font(.system(size: 11))
                            .foregroundStyle(ThemeTokens.textMuted)
                            .lineLimit(1)
                    }

                    Text(series.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text("P.\(volume.currentPage) / \(volume.totalPages) · \(series.defaultDirection.displayName) · \(volume.progressPercent)%")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .lineLimit(1)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ThemeTokens.borderSubtle)
                            Capsule()
                                .fill(ThemeTokens.accentPrimary)
                                .frame(width: geo.size.width * volume.progressRatio)
                        }
                    }
                    .frame(height: 4)
                }

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(ThemeTokens.accentPrimary)
            }
            .padding(14)
            .lightSurfaceCard(cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private var bookshelfGrid: some View {
        let spacing = horizontalSizeClass == .regular ? ThemeTokens.gridGutterPad : ThemeTokens.gridGutterPhone
        return LazyVGrid(columns: gridColumns, spacing: 18) {
            ForEach(visibleSeries) { series in
                NavigationLink {
                    ComicDetailView(series: series, onOpenVolume: onOpenVolume)
                        .applyCoverZoomNavigationTransition(
                            sourceID: series.id,
                            namespace: coverZoomNamespace,
                            enabled: !reduceMotion
                        )
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ComicCoverView(
                            coverPath: series.coverCachePath,
                            title: series.title,
                            cornerRadius: ThemeTokens.coverRadius,
                            formatBadge: series.sourceType == .local ? series.primaryFormat : series.sourceType.badgeText,
                            progress: series.overallProgressRatio
                        )
                        .applyCoverZoomTransitionSource(
                            id: series.id,
                            namespace: coverZoomNamespace,
                            enabled: !reduceMotion
                        )

                        Text(series.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textPrimary)
                            .lineLimit(readerSettings.twoLineTitlesOnBookshelf ? 2 : 1, reservesSpace: readerSettings.twoLineTitlesOnBookshelf)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let vol = series.activeVolume {
                            Text("第 \(Int(vol.volumeNumber)) 卷 · \(vol.progressPercent)%")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(ThemeTokens.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    seriesContextMenu(series)
                }
            }
        }
    }

    private var bookshelfList: some View {
        LazyVStack(spacing: 10) {
            ForEach(visibleSeries) { series in
                NavigationLink {
                    ComicDetailView(series: series, onOpenVolume: onOpenVolume)
                        .applyCoverZoomNavigationTransition(
                            sourceID: series.id,
                            namespace: coverZoomNamespace,
                            enabled: !reduceMotion
                        )
                } label: {
                    HStack(spacing: 12) {
                        ComicCoverView(
                            coverPath: series.coverCachePath,
                            title: series.title,
                            cornerRadius: ThemeTokens.listThumbRadius
                        )
                        .frame(width: 52)
                        .applyCoverZoomTransitionSource(
                            id: series.id,
                            namespace: coverZoomNamespace,
                            enabled: !reduceMotion
                        )

                        VStack(alignment: .leading, spacing: 5) {
                            Text(series.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ThemeTokens.textPrimary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)

                            HStack(spacing: 6) {
                                PillBadge(text: series.primaryFormat)
                                PillBadge(
                                    text: series.sourceType.badgeText,
                                    foreground: ThemeTokens.textSecondary,
                                    background: ThemeTokens.canvasBase
                                )
                                Text("\(series.volumes.count) 卷")
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }

                            if let vol = series.activeVolume {
                                HStack(spacing: 8) {
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(ThemeTokens.borderSubtle)
                                            Capsule()
                                                .fill(ThemeTokens.accentPrimary)
                                                .frame(width: geo.size.width * vol.progressRatio)
                                        }
                                    }
                                    .frame(height: 3)

                                    Text("\(vol.progressPercent)%")
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeTokens.textSecondary)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }

                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textMuted)
                    }
                    .padding(12)
                    .lightSurfaceCard()
                }
                .buttonStyle(.plain)
                .contextMenu {
                    seriesContextMenu(series)
                }
            }
        }
    }

    @ViewBuilder
    private func seriesContextMenu(_ series: ComicSeries) -> some View {
        let allRead = !series.volumes.isEmpty && series.volumes.allSatisfy(\.isRead)
        let hasRemoteCache = series.volumes.contains { $0.remotePath != nil && $0.localCachePath != nil }

        if let active = series.activeVolume {
            Button {
                onOpenVolume(active)
            } label: {
                Label("直接继续阅读", systemImage: "play.fill")
            }
        }

        Button {
            let markRead = !allRead
            for vol in series.volumes {
                vol.isRead = markRead
                vol.currentPage = markRead ? vol.totalPages : 1
            }
            try? modelContext.save()
        } label: {
            Label(allRead ? "标记为未读" : "标记为已读", systemImage: allRead ? "circle" : "checkmark.circle")
        }

        if !manualCollectionGroups.isEmpty {
            Menu {
                ForEach(manualCollectionGroups, id: \.name) { group in
                    Button {
                        series.collectionName = group.name
                        try? modelContext.save()
                    } label: {
                        if series.collectionName == group.name {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
                if series.collectionName != nil {
                    Divider()
                    Button(role: .destructive) {
                        series.collectionName = nil
                        try? modelContext.save()
                    } label: {
                        Label("移出当前合集", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("加入合集", systemImage: "folder.badge.plus")
            }
        }

        Button {
            if !series.isPrivateVault && readerSettings.faceIDVaultEnabled {
                Task {
                    let result = await BiometricAuthService.shared.authenticatePrivateVault()
                    if result == .authenticated || result == .unavailable {
                        await MainActor.run {
                            series.isPrivateVault = true
                            try? modelContext.save()
                        }
                    }
                }
            } else {
                series.isPrivateVault.toggle()
                try? modelContext.save()
            }
        } label: {
            Label(
                series.isPrivateVault ? "移出私密书架" : "移入私密书架",
                systemImage: series.isPrivateVault ? "lock.open" : "lock.fill"
            )
        }

        if hasRemoteCache {
            Button {
                for vol in series.volumes where vol.remotePath != nil {
                    if let path = vol.localCachePath, !path.hasPrefix("bundle://") {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    vol.localCachePath = nil
                }
                try? modelContext.save()
            } label: {
                Label("清理本地缓存", systemImage: "internaldrive")
            }
        }

        Divider()

        Button(role: .destructive) {
            ComicImporter.deleteSeries(series, from: modelContext)
        } label: {
            Label("删除作品并清理本地文件", systemImage: "trash")
        }
    }

    private var emptyStateView: some View {
        ScrollView {
            if showingPrivateVault {
                privateVaultEmptyStateView
            } else {
                firstRunOnboardingView
            }
        }
    }

    private var privateVaultEmptyStateView: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 42))
                .foregroundStyle(ThemeTokens.accentPrimary)
                .padding(18)
                .background(ThemeTokens.accentPrimary.opacity(0.12), in: Circle())

            VStack(spacing: 6) {
                Text("私密书架暂无作品")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text("在普通书架长按任意作品封面，选择「移入私密书架」即可通过 Face ID 加密收纳。")
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }

            Button {
                showingPrivateVault = false
            } label: {
                Label("返回普通书架", systemImage: "books.vertical")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(ThemeTokens.accentPrimary, in: Capsule())
            }
        }
        .padding(24)
        .lightSurfaceCard(cornerRadius: 20)
        .padding(.horizontal, 24)
        .padding(.top, 56)
    }

    private var firstRunOnboardingView: some View {
        VStack(spacing: 22) {
            // 顶部欢迎标识
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [ThemeTokens.accentPrimary, ThemeTokens.readerAccentAI],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 72, height: 72)
                        .shadow(color: ThemeTokens.accentPrimary.opacity(0.25), radius: 12, y: 6)
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("欢迎来到你的漫画书架")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("纯粹离线 · 零广告 · 画质优先的本地与私有云阅读器")
                        .font(.system(size: 13.5))
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }

            // 3 项核心能力速览
            VStack(alignment: .leading, spacing: 10) {
                onboardingFeatureRow(
                    icon: "doc.zipper",
                    tint: ThemeTokens.accentPrimary,
                    title: "多格式本地直读",
                    subtitle: "原生支持 CBZ / CBR / ZIP / PDF，零解压秒开"
                )
                onboardingFeatureRow(
                    icon: "server.rack",
                    tint: ThemeTokens.statusSuccess,
                    title: "私有云与网盘流式阅读",
                    subtitle: "直连 SMB / WebDAV / OPDS / Kavita / 广亚盘"
                )
                onboardingFeatureRow(
                    icon: "sparkles",
                    tint: ThemeTokens.readerAccentAI,
                    title: "端侧 AI 超分与离线精修",
                    subtitle: "黑白/彩页双模型自动路由，支持全量离线转换"
                )
            }
            .padding(14)
            .background(ThemeTokens.canvasBase.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))

            // 主次行动入口
            VStack(spacing: 10) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("从「文件」导入本地漫画", systemImage: "folder.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(ThemeTokens.accentPrimary, in: Capsule())
                }

                Button {
                    onSwitchToRemoteLibrary()
                } label: {
                    Label("连接 NAS / 私有云 / 网盘", systemImage: "server.rack")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ThemeTokens.accentPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(ThemeTokens.accentPrimary.opacity(0.1), in: Capsule())
                }

                Button {
                    if let demoVol = SampleLibrarySeeder.importBundledDemoComic(into: modelContext) {
                        onOpenVolume(demoVol)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.circle")
                            .font(.system(size: 13))
                        Text("先体验 1 本内置示例漫画")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .padding(.top, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(22)
        .lightSurfaceCard(cornerRadius: 22)
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
    }

    private func onboardingFeatureRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var filteredEmptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(ThemeTokens.textMuted)
            Text("当前筛选条件下暂无匹配作品")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ThemeTokens.textPrimary)
            Button {
                searchText = ""
                selectedFilter = .all
            } label: {
                Text("重置筛选与搜索")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ThemeTokens.accentPrimary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(ThemeTokens.accentPrimary.opacity(0.1), in: Capsule())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    let inspection = try ComicImporter.inspect(url: url)
                    if inspection.requiresCBRRepackagePrompt && readerSettings.cbrImportPreference == .askEveryTime {
                        pendingCBRURL = url
                    } else {
                        try ComicImporter.importLocalArchive(from: url, into: modelContext)
                    }
                } catch {
                    importErrorMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            importErrorMessage = error.localizedDescription
        }
    }

    private func performImport(url: URL, repackageCBR: Bool = false) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            try ComicImporter.importLocalArchive(from: url, into: modelContext, repackageCBRToCBZ: repackageCBR)
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 智能合集与手动合集视图 (SPEC v1.2 §4.1)

    private var activeCollectionHeaderBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.snappy) {
                    activeSmartCollectionRule = nil
                    activeSmartCollectionTitle = nil
                    activeManualCollectionName = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text("全部合集")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(ThemeTokens.accentPrimary)
            }

            Text("·")
                .foregroundStyle(ThemeTokens.textMuted)

            Text(activeSmartCollectionTitle ?? activeManualCollectionName ?? "")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(1)

            Spacer()

            Text("\(visibleSeries.count) 部")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ThemeTokens.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .lightSurfaceCard(cornerRadius: 12)
    }

    private var collectionsHubView: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. 智能合集分组
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("智能合集")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Spacer()
                    Button {
                        showCreateSmartCollectionSheet = true
                    } label: {
                        Label("新建规则", systemImage: "plus.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ThemeTokens.accentPrimary)
                    }
                }

                VStack(spacing: 10) {
                    ForEach(BuiltInSmartCollection.all) { item in
                        let count = SmartCollectionEvaluator.filter(seriesList: vaultScopedSeries, rule: item.rule).count
                        smartCollectionRow(
                            title: item.name,
                            subtitle: item.subtitle,
                            icon: item.iconName,
                            count: count
                        ) {
                            withAnimation(.snappy) {
                                activeSmartCollectionTitle = item.name
                                activeSmartCollectionRule = item.rule
                                activeManualCollectionName = nil
                            }
                        }
                    }

                    ForEach(customSmartCollections) { custom in
                        let rule = custom.rule
                        let count = SmartCollectionEvaluator.filter(seriesList: vaultScopedSeries, rule: rule).count
                        smartCollectionRow(
                            title: custom.name,
                            subtitle: "自定义智能合集",
                            icon: custom.iconName,
                            count: count
                        ) {
                            withAnimation(.snappy) {
                                activeSmartCollectionTitle = custom.name
                                activeSmartCollectionRule = rule
                                activeManualCollectionName = nil
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                modelContext.delete(custom)
                                try? modelContext.save()
                            } label: {
                                Label("删除智能合集", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            // 2. 手动合集分组
            VStack(alignment: .leading, spacing: 10) {
                Text("手动合集")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ThemeTokens.textPrimary)

                if manualCollectionGroups.isEmpty {
                    Text("暂无手动合集，可在作品详情页点击「加入合集」创建。")
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lightSurfaceCard()
                } else {
                    VStack(spacing: 10) {
                        ForEach(manualCollectionGroups, id: \.name) { group in
                            smartCollectionRow(
                                title: group.name,
                                subtitle: "手动整理合集",
                                icon: "folder.fill",
                                count: group.count
                            ) {
                                withAnimation(.snappy) {
                                    activeManualCollectionName = group.name
                                    activeSmartCollectionRule = nil
                                    activeSmartCollectionTitle = nil
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func smartCollectionRow(
        title: String,
        subtitle: String,
        icon: String,
        count: Int,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ThemeTokens.accentPrimary)
                    .frame(width: 36, height: 36)
                    .background(ThemeTokens.accentPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                Spacer()

                Text("\(count)")
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.textSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textMuted)
            }
            .padding(12)
            .lightSurfaceCard()
        }
        .buttonStyle(.plain)
    }
}

/// 新建自定义智能合集弹窗 (SPEC v1.2 §4.1)
struct CreateSmartCollectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name = ""
    @State private var readingStatus: SmartCollectionReadingStatus = .any
    @State private var offlineOnly = false
    @State private var directionFilter: String = "any"
    @State private var tagKeyword = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("合集名称") {
                    TextField("例如：科幻离线收藏", text: $name)
                }

                Section("筛选条件（全部满足）") {
                    Picker("阅读状态", selection: $readingStatus) {
                        ForEach(SmartCollectionReadingStatus.allCases) { st in
                            Text(st.rawValue).tag(st)
                        }
                    }

                    Picker("阅读方向", selection: $directionFilter) {
                        Text("不限").tag("any")
                        Text("右翻 RTL（日漫）").tag("rtl")
                        Text("左翻 LTR（美漫/国漫）").tag("ltr")
                        Text("条漫模式").tag("webtoon")
                    }

                    Toggle("仅包含本地离线可读作品", isOn: $offlineOnly)

                    TextField("标签或标题关键词（可选）", text: $tagKeyword)
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("新建智能合集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        let dir: ReadingDirection? = switch directionFilter {
                        case "rtl": .rtl
                        case "ltr": .ltr
                        case "webtoon": .webtoon
                        default: nil
                        }
                        let rule = SmartCollectionRule(
                            readingStatus: readingStatus,
                            offlineOnly: offlineOnly,
                            direction: dir,
                            tagKeyword: tagKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : tagKeyword
                        )
                        let collection = SmartCollection(
                            name: trimmed,
                            iconName: "sparkles.rectangle.stack",
                            rule: rule
                        )
                        modelContext.insert(collection)
                        try? modelContext.save()
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - iOS 18+ 原生封面缩放转场（iOS 17.x 与减弱动态效果自动降级，SPEC v1.3 §3.2 & §6）

private extension View {
    @ViewBuilder
    func applyCoverZoomTransitionSource(id: UUID, namespace: Namespace.ID, enabled: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *), enabled {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func applyCoverZoomNavigationTransition(sourceID: UUID, namespace: Namespace.ID, enabled: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *), enabled {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

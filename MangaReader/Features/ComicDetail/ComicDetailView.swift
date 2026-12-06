import SwiftUI
import SwiftData

/// 04 作品详情页（浅色极简风：模糊头图、ComicInfo 胶囊、主操作栏、折叠简介、卷列表）
struct ComicDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderSettings.self) private var readerSettings
    @Query private var allBindings: [TrackingBinding]
    @Bindable var series: ComicSeries
    let onOpenVolume: (ComicVolume) -> Void

    @State private var isSummaryExpanded = false
    @State private var sortAscending = true
    @State private var isBatchManaging = false
    @State private var selectedVolumeIDs: Set<UUID> = []
    @State private var showCollectionSheet = false
    @State private var showMetadataMatchSheet = false
    @State private var showTrackingBindSheet = false
    @State private var trackingConflict: (binding: TrackingBinding, remoteProgress: Int, localProgress: Int)?
    @State private var trackingBanner: String?
    @State private var newCollectionName = ""

    private var seriesBindings: [TrackingBinding] {
        allBindings.filter { $0.series?.id == series.id }
    }
    @State private var volumeDownloadProgress: [UUID: Double] = [:]
    @State private var batchDownloadTask: Task<Void, Never>?
    @State private var downloadStatusBanner: String?
    @State private var offlineSRService = OfflineSuperResolutionService.shared

    private var displayedVolumes: [ComicVolume] {
        let sorted = series.sortedVolumes
        return sortAscending ? sorted : sorted.reversed()
    }

    var body: some View {
        List {
            heroHeader
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            trackingBadgesRow
                .listRowInsets(EdgeInsets(top: 12, leading: ThemeTokens.screenHorizontalPadding, bottom: 0, trailing: ThemeTokens.screenHorizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            primaryActionBar
                .listRowInsets(EdgeInsets(top: 14, leading: ThemeTokens.screenHorizontalPadding, bottom: 0, trailing: ThemeTokens.screenHorizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if let downloadStatusBanner {
                HStack(spacing: 8) {
                    if batchDownloadTask != nil || !volumeDownloadProgress.isEmpty {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ThemeTokens.statusSuccess)
                    }
                    Text(downloadStatusBanner)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Spacer()
                    if batchDownloadTask != nil {
                        Button("取消") {
                            batchDownloadTask?.cancel()
                            batchDownloadTask = nil
                            volumeDownloadProgress.removeAll()
                            self.downloadStatusBanner = "已取消离线缓存"
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .lightSurfaceCard(cornerRadius: 12)
                .listRowInsets(EdgeInsets(top: 12, leading: ThemeTokens.screenHorizontalPadding, bottom: 0, trailing: ThemeTokens.screenHorizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            summaryCard
                .listRowInsets(EdgeInsets(top: 14, leading: ThemeTokens.screenHorizontalPadding, bottom: 0, trailing: ThemeTokens.screenHorizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            volumesHeaderRow
                .listRowInsets(EdgeInsets(top: 18, leading: ThemeTokens.screenHorizontalPadding, bottom: 8, trailing: ThemeTokens.screenHorizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            ForEach(displayedVolumes) { volume in
                volumeRow(volume)
                    .lightSurfaceCard(cornerRadius: 12)
                    .listRowInsets(EdgeInsets(top: 4, leading: ThemeTokens.screenHorizontalPadding, bottom: 4, trailing: ThemeTokens.screenHorizontalPadding))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            volume.isRead.toggle()
                            if volume.isRead {
                                volume.currentPage = volume.totalPages
                            } else {
                                volume.currentPage = 1
                            }
                            try? modelContext.save()
                        } label: {
                            Label(volume.isRead ? "标为未读" : "标为已读", systemImage: volume.isRead ? "circle" : "checkmark.circle.fill")
                        }
                        .tint(ThemeTokens.accentPrimary)

                        if let localURL = volume.resolvedLocalCacheURL, !offlineSRService.isRunning {
                            let alreadyUpscaled = OfflineSuperResolutionService.isOfflineUpscaled(at: localURL)
                            Button {
                                downloadStatusBanner = "已加入离线超分队列：\(volume.title)（可在「设置 -> 端侧 AI 超分引擎」查看进度）"
                                offlineSRService.startBatchConversion(
                                    targetURLs: [localURL],
                                    forceReconvert: alreadyUpscaled,
                                    strength: readerSettings.aiStrength,
                                    preserveScreentone: readerSettings.preserveScreentone,
                                    volumes: series.sortedVolumes,
                                    modelContext: modelContext
                                )
                            } label: {
                                Label(alreadyUpscaled ? "重超分" : "离线超分", systemImage: "sparkles")
                            }
                            .tint(ThemeTokens.readerAccentAI)
                        }

                        if volume.localCachePath != nil {
                            Button {
                                if let path = volume.localCachePath, !path.hasPrefix("bundle://") {
                                    try? FileManager.default.removeItem(atPath: path)
                                }
                                volume.localCachePath = nil
                                try? modelContext.save()
                            } label: {
                                Label("清理缓存", systemImage: "trash")
                            }
                            .tint(.orange)
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await RemoteLibraryScanner.shared.indexMissingPageCounts(for: series, context: modelContext)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        series.isPrivateVault.toggle()
                        try? modelContext.save()
                    } label: {
                        Label(
                            series.isPrivateVault ? "移出私密书架" : "移入 Face ID 私密书架",
                            systemImage: series.isPrivateVault ? "lock.open" : "lock.fill"
                        )
                    }
                    Button {
                        showCollectionSheet = true
                    } label: {
                        Label("加入合集", systemImage: "folder.badge.plus")
                    }
                    Button {
                        showMetadataMatchSheet = true
                    } label: {
                        Label("刮削元数据", systemImage: "sparkles.rectangle.stack")
                    }
                    Button {
                        showTrackingBindSheet = true
                    } label: {
                        Label("关联 Bangumi / AniList", systemImage: "link.badge.plus")
                    }
                    if series.sourceType == .kavita {
                        Button {
                            Task { await refreshKavitaMetadata() }
                        } label: {
                            Label("刷新 Kavita 元数据", systemImage: "arrow.clockwise")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(ThemeTokens.textPrimary)
                }
            }
        }
        .task {
            let hasInvalidOrder = series.volumes.contains { abs($0.volumeNumber) >= 99_999 }
            if series.sourceType == .kavita && (series.summary.isEmpty || series.author == "Kavita" || series.tags.isEmpty || hasInvalidOrder) {
                await refreshKavitaMetadata()
            }
            let autoBound = await TrackingSyncService.shared.autoBindIfPossible(
                series: series,
                incognitoMode: readerSettings.incognitoMode,
                context: modelContext
            )
            for binding in autoBound {
                syncSingleBinding(binding)
            }
        }
        .sheet(isPresented: $showMetadataMatchSheet) {
            MetadataMatchSheet(series: series)
        }
        .sheet(isPresented: $showTrackingBindSheet) {
            TrackingBindSheet(series: series, existingBindings: seriesBindings) { binding in
                syncSingleBinding(binding)
            }
        }
        .alert(
            "远端阅读进度更高",
            isPresented: Binding(
                get: { trackingConflict != nil },
                set: { if !$0 { trackingConflict = nil } }
            )
        ) {
            Button("拉取远端进度到本地") {
                if let conflict = trackingConflict {
                    applyRemoteProgressLocally(conflict.remoteProgress, binding: conflict.binding)
                }
                trackingConflict = nil
            }
            Button("忽略", role: .cancel) {
                trackingConflict = nil
            }
        } message: {
            if let conflict = trackingConflict {
                Text("\(conflict.binding.providerEnum.displayName) 记录已读至第 \(conflict.remoteProgress) 卷，高于本地（第 \(conflict.localProgress) 卷）。为防止进度倒退，未自动覆盖远端。")
            }
        }
        .sheet(isPresented: $showCollectionSheet) {
            NavigationStack {
                Form {
                    Section("合集名称") {
                        TextField("例如：科幻收藏、完结经典", text: $newCollectionName)
                    }
                }
                .navigationTitle("加入合集")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showCollectionSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let trimmed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                            series.collectionName = trimmed.isEmpty ? nil : trimmed
                            try? modelContext.save()
                            showCollectionSheet = false
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            // 高斯模糊封面背景向下渐变融入 #F2F2F7
            ZStack {
                ComicCoverView(coverPath: series.coverCachePath, title: series.title, cornerRadius: 0)
                    .blur(radius: 28)
                    .scaleEffect(1.25)
                    .opacity(0.45)

                LinearGradient(
                    colors: [.clear, ThemeTokens.canvasBase.opacity(0.85), ThemeTokens.canvasBase],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: 220)
            .clipped()

            HStack(alignment: .bottom, spacing: 16) {
                ComicCoverView(
                    coverPath: series.coverCachePath,
                    title: series.title,
                    cornerRadius: ThemeTokens.coverRadius
                )
                .frame(width: 112)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text(series.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(series.author)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ThemeTokens.textSecondary)

                    HStack(spacing: 6) {
                        PillBadge(text: series.defaultDirection.shortBadge)
                        PillBadge(
                            text: series.primaryFormat,
                            foreground: ThemeTokens.textPrimary,
                            background: ThemeTokens.surfaceCard
                        )
                    }

                    Text("\(series.isOngoing ? "连载中" : "已完结") · \(series.volumes.count) 卷 · \(series.sourceName)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .lineLimit(1)
                }
                .padding(.bottom, 4)
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.top, 24)
        }
    }

    private var primaryActionBar: some View {
        HStack(spacing: 10) {
            if let active = series.activeVolume {
                Button {
                    onOpenVolume(active)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("继续阅读 · 第 \(Int(active.volumeNumber)) 卷 (P.\(active.currentPage))")
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(ThemeTokens.accentPrimary, in: Capsule())
                }
                .buttonStyle(.borderless)
            }

            Button {
                startBatchDownload()
            } label: {
                Group {
                    if batchDownloadTask != nil {
                        ProgressView().tint(ThemeTokens.accentPrimary)
                    } else {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(ThemeTokens.textPrimary)
                    }
                }
                .frame(width: 46, height: 46)
                .lightSurfaceCard(cornerRadius: 23)
            }
            .buttonStyle(.borderless)
            .disabled(batchDownloadTask != nil)
            .accessibilityLabel("离线缓存全部卷")

            Button {
                newCollectionName = series.collectionName ?? ""
                showCollectionSheet = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 19))
                    .foregroundStyle(ThemeTokens.textPrimary)
                    .frame(width: 46, height: 46)
                    .lightSurfaceCard(cornerRadius: 23)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("加入合集")
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !series.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(series.tags, id: \.self) { tag in
                            PillBadge(
                                text: tag,
                                foreground: ThemeTokens.textSecondary,
                                background: ThemeTokens.canvasBase
                            )
                        }
                    }
                }
            }

            Text(series.summary.isEmpty ? "暂无作品简介（支持自动解析 ComicInfo.xml 或从 Bangumi / AniList 刮削元数据）。" : series.summary)
                .font(.system(size: 14))
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(isSummaryExpanded ? nil : 3)
                .lineSpacing(3)

            if series.summary.isEmpty {
                Button {
                    showMetadataMatchSheet = true
                } label: {
                    Label("刮削元数据", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ThemeTokens.accentPrimary)
                }
                .buttonStyle(.borderless)
            } else if series.summary.count > 60 {
                Button(isSummaryExpanded ? "收起简介" : "展开全部") {
                    withAnimation(.snappy) { isSummaryExpanded.toggle() }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ThemeTokens.accentPrimary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lightSurfaceCard()
    }

    private var volumesHeaderRow: some View {
        HStack {
            Text("卷 / 话列表 (\(series.volumes.count))")
                .font(.system(size: 16, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(ThemeTokens.textPrimary)

            Spacer()

            Button {
                withAnimation { sortAscending.toggle() }
            } label: {
                Label(sortAscending ? "升序" : "降序", systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textSecondary)
            }
            .buttonStyle(.plain)

            Button(isBatchManaging ? "完成" : "批量管理") {
                withAnimation {
                    isBatchManaging.toggle()
                    if !isBatchManaging { selectedVolumeIDs.removeAll() }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ThemeTokens.accentPrimary)
        }
    }

    private func volumeRow(_ volume: ComicVolume) -> some View {
        Button {
            if isBatchManaging {
                if selectedVolumeIDs.contains(volume.id) {
                    selectedVolumeIDs.remove(volume.id)
                } else {
                    selectedVolumeIDs.insert(volume.id)
                }
            } else {
                onOpenVolume(volume)
            }
        } label: {
            HStack(spacing: 12) {
                if isBatchManaging {
                    Image(systemName: selectedVolumeIDs.contains(volume.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(ThemeTokens.accentPrimary)
                }

                ComicCoverView(
                    coverPath: series.coverCachePath,
                    title: volume.title,
                    cornerRadius: ThemeTokens.listThumbRadius
                )
                .frame(width: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(volume.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        let pageLabel = volume.totalPages > 1 ? "\(volume.totalPages) 页" : "解析页数中"
                        Text("\(pageLabel) · \(volume.fileFormat)")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if let localURL = volume.resolvedLocalCacheURL,
                   OfflineSuperResolutionService.isOfflineUpscaled(at: localURL) {
                    PillBadge(
                        text: "AI HD",
                        foreground: ThemeTokens.readerAccentAI,
                        background: ThemeTokens.readerAccentAI.opacity(0.12)
                    )
                }

                // 阅读状态徽章（与缓存图标解耦）
                if volume.isRead {
                    PillBadge(
                        text: "已读",
                        foreground: ThemeTokens.statusSuccess,
                        background: ThemeTokens.statusSuccess.opacity(0.14)
                    )
                } else if volume.currentPage > 1 {
                    PillBadge(text: "\(volume.progressPercent)%")
                } else {
                    PillBadge(
                        text: "未读",
                        foreground: ThemeTokens.textSecondary,
                        background: ThemeTokens.canvasBase
                    )
                }

                if let progress = volumeDownloadProgress[volume.id] {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.accentPrimary)
                        .frame(width: 34, alignment: .trailing)
                } else if volume.cacheState == .cachedLocally {
                    VolumeCacheStatusIcon(state: .cachedLocally)
                } else {
                    Button {
                        downloadSingleVolume(volume)
                    } label: {
                        VolumeCacheStatusIcon(state: volume.cacheState)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                volume.isRead.toggle()
                if volume.isRead { volume.currentPage = volume.totalPages }
                try? modelContext.save()
            } label: {
                Label(volume.isRead ? "标记为未读" : "标记为已读", systemImage: "checkmark.circle")
            }

            if let localURL = volume.resolvedLocalCacheURL, !offlineSRService.isRunning {
                let alreadyUpscaled = OfflineSuperResolutionService.isOfflineUpscaled(at: localURL)
                Button {
                    downloadStatusBanner = "已加入离线超分队列：\(volume.title)（可在「设置 -> 端侧 AI 超分引擎」查看进度）"
                    offlineSRService.startBatchConversion(
                        targetURLs: [localURL],
                        forceReconvert: alreadyUpscaled,
                        strength: readerSettings.aiStrength,
                        preserveScreentone: readerSettings.preserveScreentone,
                        volumes: series.sortedVolumes,
                        modelContext: modelContext
                    )
                } label: {
                    Label(alreadyUpscaled ? "重新离线超分" : "离线全量超分（免实时计算）", systemImage: "sparkles")
                }
            }

            if volume.localCachePath != nil {
                Button(role: .destructive) {
                    if let path = volume.localCachePath, !path.hasPrefix("bundle://") {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    volume.localCachePath = nil
                    try? modelContext.save()
                } label: {
                    Label("清理本卷缓存", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - 真实单卷与批量离线下载

    private func startBatchDownload() {
        let targets: [ComicVolume]
        if isBatchManaging && !selectedVolumeIDs.isEmpty {
            targets = series.sortedVolumes.filter { selectedVolumeIDs.contains($0.id) && $0.cacheState != .cachedLocally }
        } else {
            targets = series.sortedVolumes.filter { $0.cacheState != .cachedLocally }
        }

        guard !targets.isEmpty else {
            downloadStatusBanner = "所有分卷均已离线缓存"
            return
        }

        batchDownloadTask = Task {
            var completed = 0
            for vol in targets {
                if Task.isCancelled { break }
                await MainActor.run {
                    downloadStatusBanner = "正在缓存 (\(completed + 1)/\(targets.count))：\(vol.title)"
                }
                let ok = await performVolumeDownload(vol)
                if ok { completed += 1 }
            }
            await MainActor.run {
                batchDownloadTask = nil
                downloadStatusBanner = "离线缓存完成：成功 \(completed) / \(targets.count) 卷"
            }
        }
    }

    private func downloadSingleVolume(_ volume: ComicVolume) {
        guard volumeDownloadProgress[volume.id] == nil else { return }
        Task {
            await MainActor.run {
                downloadStatusBanner = "正在缓存：\(volume.title)"
            }
            let ok = await performVolumeDownload(volume)
            await MainActor.run {
                downloadStatusBanner = ok ? "已离线缓存：\(volume.title)" : "缓存失败：\(volume.title)"
            }
        }
    }

    @discardableResult
    private func performVolumeDownload(_ volume: ComicVolume) async -> Bool {
        guard let remoteStr = volume.remotePath else { return false }
        let volID = volume.id

        // 解析凭证
        var username: String?
        var password: String?
        if let srcID = volume.remoteSourceID ?? series.remoteSourceID {
            let desc = FetchDescriptor<RemoteSource>(predicate: #Predicate { $0.id == srcID })
            username = (try? modelContext.fetch(desc))?.first?.username
            password = KeychainService.shared.loadSecret(forAccount: srcID.uuidString)
        }

        StorageManager.shared.ensureDirectoriesExist()
        let rawExt = volume.fileFormat.lowercased()
        let safeExt = (rawExt == "kavita") ? "cbz" : rawExt
        let safeTitle = volume.title.replacingOccurrences(of: "/", with: "_")
        let destURL = StorageManager.shared.localComicsDirectory.appendingPathComponent("\(safeTitle)_\(volID.uuidString.prefix(6)).\(safeExt)")

        await MainActor.run { volumeDownloadProgress[volID] = 0.01 }

        do {
            if case .chapter(let srcID, _, _, _, let chapterId, _)? = KavitaURLCodec.parse(remoteStr) {
                await MainActor.run { volumeDownloadProgress[volID] = 0.2 }
                try await KavitaClient.shared.downloadChapter(
                    sourceID: srcID,
                    chapterId: chapterId,
                    to: destURL
                )
            } else if let parsed = GuangYaPanURLCodec.parse(remoteStr) {
                let signedURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                    sourceID: parsed.sourceID,
                    fileID: parsed.fileID
                )
                let downloaded = try await DownloadManager.shared.download(
                    from: signedURL,
                    suggestedFilename: destURL.lastPathComponent,
                    authHeader: nil,
                    toTemporaryCache: false,
                    onProgress: { ratio in
                        Task { @MainActor in volumeDownloadProgress[volID] = ratio }
                    }
                )
                if downloaded != destURL {
                    try? FileManager.default.removeItem(at: destURL)
                    try? FileManager.default.moveItem(at: downloaded, to: destURL)
                }
            } else if remoteStr.lowercased().hasPrefix("smb://") {
                try await SMBClient().downloadFile(
                    urlString: remoteStr,
                    username: username,
                    password: password,
                    to: destURL,
                    onProgress: { ratio in
                        Task { @MainActor in volumeDownloadProgress[volID] = ratio }
                    }
                )
            } else if let httpURL = URL(string: remoteStr) {
                let authHeader: String? = (username != nil && password != nil)
                    ? WebDAVClient.makeBasicAuthHeader(username: username!, password: password!)
                    : nil
                let downloaded = try await DownloadManager.shared.download(
                    from: httpURL,
                    suggestedFilename: destURL.lastPathComponent,
                    authHeader: authHeader,
                    toTemporaryCache: false,
                    onProgress: { ratio in
                        Task { @MainActor in volumeDownloadProgress[volID] = ratio }
                    }
                )
                if downloaded != destURL {
                    try? FileManager.default.removeItem(at: destURL)
                    try? FileManager.default.moveItem(at: downloaded, to: destURL)
                }
            } else {
                await MainActor.run { volumeDownloadProgress.removeValue(forKey: volID) }
                return false
            }

            // 下载后顺带刷新真实页数
            var resolvedPages = volume.totalPages
            if let reader = try? ZipArchiveReader(url: destURL), reader.pageCount > 0 {
                resolvedPages = reader.pageCount
            } else if let reader = try? PDFArchiveReader(url: destURL), reader.pageCount > 0 {
                resolvedPages = reader.pageCount
            } else if let reader = try? RarArchiveReader(url: destURL), reader.pageCount > 0 {
                resolvedPages = reader.pageCount
            }

            await MainActor.run {
                volume.localCachePath = destURL.path
                if resolvedPages > 0 { volume.totalPages = resolvedPages }
                try? modelContext.save()
                volumeDownloadProgress.removeValue(forKey: volID)
            }
            return true
        } catch {
            await MainActor.run {
                volumeDownloadProgress.removeValue(forKey: volID)
            }
            return false
        }
    }

    /// 从 Kavita 服务端拉取并更新当前系列的作者、简介、标签、连载状态与封面
    @MainActor
    private func refreshKavitaMetadata() async {
        guard series.sourceType == .kavita else { return }
        let sampleRemotePath = series.volumes.compactMap(\.remotePath).first
        guard let remotePath = sampleRemotePath,
              let route = KavitaURLCodec.parse(remotePath) else { return }

        let sourceID: UUID
        let seriesId: Int
        switch route {
        case .chapter(let sid, _, let serId, _, _, _):
            sourceID = sid
            seriesId = serId
        case .series(let sid, _, let serId):
            sourceID = sid
            seriesId = serId
        default:
            return
        }

        if let meta = try? await KavitaClient.shared.fetchSeriesMetadata(sourceID: sourceID, seriesId: seriesId) {
            if let author = meta.resolvedAuthor {
                series.author = author
            }
            if !meta.cleanedSummary.isEmpty {
                series.summary = meta.cleanedSummary
            }
            if !meta.resolvedTags.isEmpty {
                series.tags = meta.resolvedTags
            }
            if let ongoing = meta.isOngoingStatus {
                series.isOngoing = ongoing
            }
        }

        // 同时修正旧版同步遗留的哨兵卷号（如 -100000）并按 Kavita 真实顺序重排
        if let kavitaVolumes = try? await KavitaClient.shared.fetchVolumes(sourceID: sourceID, seriesId: seriesId) {
            var orderByChapterID: [Int: (Double, String)] = [:]
            var seq = 1.0
            for kv in kavitaVolumes {
                let chapters = kv.sortedChapters
                for ch in chapters {
                    let title: String
                    if chapters.count == 1,
                       let volName = kv.name,
                       !volName.isEmpty,
                       volName != "0",
                       kv.validVolumeNumber != nil {
                        title = volName
                    } else {
                        title = ch.displayTitle
                    }
                    let num = ch.validChapterNumber ?? kv.validVolumeNumber ?? seq
                    orderByChapterID[ch.id] = (num, title)
                    seq += 1
                }
            }
            for vol in series.volumes {
                if let rp = vol.remotePath,
                   case .chapter(_, _, _, _, let chId, _)? = KavitaURLCodec.parse(rp),
                   let (num, title) = orderByChapterID[chId] {
                    vol.volumeNumber = num
                    vol.title = title
                }
            }
        }
        try? modelContext.save()
    }

    // MARK: - 第三方进度追踪胶囊与同步 (SPEC v1.2 §3.1)

    @ViewBuilder
    private var trackingBadgesRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if seriesBindings.isEmpty {
                        Button {
                            showTrackingBindSheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "link.badge.plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("关联 Bangumi / AniList")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(ThemeTokens.accentPrimary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(ThemeTokens.accentPrimary.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.borderless)
                    } else {
                        ForEach(seriesBindings) { binding in
                            Menu {
                                Button {
                                    syncSingleBinding(binding)
                                } label: {
                                    Label("立即同步进度", systemImage: "arrow.triangle.2.circlepath")
                                }
                                Button(role: .destructive) {
                                    TrackingSyncService.shared.markAutoBindDismissed(seriesID: series.id, provider: binding.providerEnum)
                                    modelContext.delete(binding)
                                    try? modelContext.save()
                                    trackingBanner = "已解除 \(binding.providerEnum.displayName) 关联"
                                } label: {
                                    Label("解除关联", systemImage: "link.badge.minus")
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 11))
                                    let scoreText = binding.remoteScore.map { String(format: " ★%.1f", $0) } ?? ""
                                    let syncedText = binding.lastSyncedChapter > 0 ? " · 第\(Int(binding.lastSyncedChapter))卷" : ""
                                    Text("\(binding.providerEnum.displayName)\(scoreText)\(syncedText)")
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(ThemeTokens.statusSuccess)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(ThemeTokens.statusSuccess.opacity(0.12), in: Capsule())
                            }
                        }

                        if seriesBindings.count < TrackingProvider.allCases.count {
                            Button {
                                showTrackingBindSheet = true
                            } label: {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(ThemeTokens.accentPrimary)
                            }
                        }
                    }
                }
            }

            if let trackingBanner {
                Text(trackingBanner)
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }
        }
    }

    private func syncSingleBinding(_ binding: TrackingBinding) {
        let progress = TrackingSyncService.computeLocalProgress(for: series)
        let incognito = readerSettings.incognitoMode
        let isPrivate = series.isPrivateVault

        Task {
            let decision = await TrackingSyncService.shared.syncBinding(
                provider: binding.providerEnum,
                subjectID: binding.remoteSubjectID,
                localProgress: progress.completedVolumeCount,
                isCompleted: progress.isFullyCompleted,
                incognitoMode: incognito,
                isPrivateVault: isPrivate
            )
            await MainActor.run {
                switch decision {
                case .pushed(let count):
                    binding.lastSyncedChapter = Double(count)
                    binding.lastSyncedAt = Date()
                    try? modelContext.save()
                    trackingBanner = "已同步至 \(binding.providerEnum.displayName)（第 \(count) 卷）"
                case .remoteAhead(let remote, let local):
                    trackingConflict = (binding, remote, local)
                case .blockedByPrivacy:
                    trackingBanner = "无痕模式或隐私书架已自动阻断第三方上报"
                case .notAuthorized:
                    trackingBanner = "请先在「设置 → 第三方进度追踪」登录 \(binding.providerEnum.displayName)"
                case .queuedOffline:
                    trackingBanner = "网络异常，已加入离线待同步队列，联网后自动重试"
                }
            }
        }
    }

    private func applyRemoteProgressLocally(_ remoteVolumes: Int, binding: TrackingBinding) {
        let sorted = series.sortedVolumes
        for (idx, vol) in sorted.enumerated() where idx < remoteVolumes {
            vol.isRead = true
            vol.currentPage = max(vol.currentPage, vol.totalPages)
        }
        binding.lastSyncedChapter = Double(remoteVolumes)
        binding.lastSyncedAt = Date()
        try? modelContext.save()
        trackingBanner = "已从 \(binding.providerEnum.displayName) 拉取进度至第 \(remoteVolumes) 卷"
    }
}

import SwiftUI
import SwiftData

/// 08 设置与存储管理（空间占比条、一键清缓存、热区/手柄二级页、同步与隐私、页脚文案）
struct SettingsView: View {
    @Environment(ReaderSettings.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var breakdown = StorageManager.shared.calculateBreakdown()
    @State private var isCleaningCache = false
    @State private var cleanupBannerText: String?
    @State private var isBatchScraping = false
    @State private var scrapeStatusText: String?
    @State private var cacheClearedHapticToken = 0

    var body: some View {
        @Bindable var bindableSettings = settings

        List {
            // 1. 置顶存储空间与缓存卡片
            Section {
                storageBreakdownCard
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                NavigationLink {
                    LocalOfflineDirectoryView()
                } label: {
                    Text("本地离线目录管理")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeTokens.textPrimary)
                }
            } header: {
                Text("存储空间与缓存")
            }

            // 2. 阅读与书架偏好
            Section("阅读与书架偏好") {
                NavigationLink {
                    TapZoneSettingsView()
                } label: {
                    HStack {
                        Label("默认翻页与热区", systemImage: "hand.tap")
                        Spacer()
                        Text(settings.tapZonePreset.title)
                            .font(.subheadline)
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .lineLimit(1)
                    }
                }

                Toggle(isOn: $bindableSettings.twoLineTitlesOnBookshelf) {
                    Label("书架显示双行完整长书名", systemImage: "text.alignleft")
                }

                Toggle(isOn: $bindableSettings.autoScrapeMetadata) {
                    Label("自动刮削外部元数据", systemImage: "sparkles.rectangle.stack")
                }

                Button {
                    runBatchMetadataScrape()
                } label: {
                    HStack {
                        Label("一键补全书架缺失元数据", systemImage: "wand.and.stars")
                            .foregroundStyle(ThemeTokens.accentPrimary)
                        Spacer()
                        if isBatchScraping {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                }
                .disabled(isBatchScraping)

                if let scrapeStatusText {
                    Text(scrapeStatusText)
                        .font(.caption)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                NavigationLink {
                    AISuperResSettingsView()
                } label: {
                    HStack {
                        Label("端侧 AI 超分引擎", systemImage: "sparkles")
                        Spacer()
                        PillBadge(
                            text: "NEURAL",
                            foreground: ThemeTokens.readerAccentAI,
                            background: ThemeTokens.readerAccentAI.opacity(0.12)
                        )
                        Text(ModelDownloadManager.shared.status.badgeText)
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            // 3. 隐私与安全
            Section("隐私与安全") {
                NavigationLink {
                    TrackingSettingsView()
                } label: {
                    HStack {
                        Label("第三方进度追踪", systemImage: "arrow.triangle.2.circlepath.circle")
                        Spacer()
                        let count = TrackingAuthService.shared.authorizedProvidersCount
                        Text(count > 0 ? "已授权 \(count) 个" : "未授权")
                            .font(.subheadline)
                            .foregroundStyle(count > 0 ? ThemeTokens.statusSuccess : ThemeTokens.textSecondary)
                    }
                }
                NavigationLink {
                    ReadingStatsView()
                } label: {
                    Label("本地阅读统计", systemImage: "chart.bar.xaxis")
                }
                Toggle(isOn: $bindableSettings.faceIDVaultEnabled) {
                    Label("生物识别与私密书架 (Face ID)", systemImage: "faceid")
                }
                Toggle(isOn: $bindableSettings.incognitoMode) {
                    Label("无痕阅读模式", systemImage: "eye.slash")
                }
                Toggle(isOn: $bindableSettings.backgroundPrivacyBlur) {
                    Label("多任务后台模糊与防窥", systemImage: "lock.shield")
                }
            }

            // 4. 外观与关于
            Section("外观与关于") {
                NavigationLink {
                    AppIconPickerView()
                } label: {
                    Label("应用图标", systemImage: "square.grid.2x2")
                }

                NavigationLink {
                    DiagnosticLogsView()
                } label: {
                    HStack {
                        Label("诊断日志与一键上报", systemImage: "doc.text.magnifyingglass")
                        Spacer()
                        Text(StorageBreakdown.format(DiagnosticLogService.shared.totalLogSizeBytes()))
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                }

                HStack {
                    Label("当前版本", systemImage: "info.circle")
                    Spacer()
                    let info = Bundle.main.infoDictionary
                    let ver = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
                    let build = (info?["CFBundleVersion"] as? String) ?? "1"
                    Text("v\(ver) (\(build))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                HStack {
                    Label("已就绪存储引擎", systemImage: "externaldrive.connected.to.line.below")
                    Spacer()
                    HStack(spacing: 4) {
                        PillBadge(text: "SMB")
                        PillBadge(text: "WebDAV")
                        PillBadge(text: "OPDS")
                        PillBadge(text: "Kavita")
                    }
                }

                VStack(spacing: 4) {
                    Text("Taka")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("纯粹离线 · 零追踪 · 零广告 · 免费纯净")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("专为漫画收藏者打造的画质优先本地与私有云阅读器")
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle("设置")
        .sensoryFeedback(.success, trigger: cacheClearedHapticToken)
        .onAppear {
            breakdown = StorageManager.shared.calculateBreakdown()
        }
    }

    private func runBatchMetadataScrape() {
        isBatchScraping = true
        scrapeStatusText = "正在检查缺失元数据的作品..."
        Task { @MainActor in
            let allSeries = (try? modelContext.fetch(FetchDescriptor<ComicSeries>())) ?? []
            let targets = allSeries.filter { s in
                s.summary.isEmpty || s.author.isEmpty || s.author == "未知作者" || s.author == "Kavita"
            }
            guard !targets.isEmpty else {
                scrapeStatusText = "书架所有作品均已有完整元数据。"
                isBatchScraping = false
                return
            }

            var updated = 0
            for (idx, series) in targets.enumerated() {
                scrapeStatusText = "正在补全 (\(idx + 1)/\(targets.count))：\(series.title)"
                let ok = await MetadataScraperService.shared.autoScrapeIfMissing(
                    series: series,
                    context: modelContext
                )
                if ok { updated += 1 }
                try? await Task.sleep(for: .milliseconds(550))
            }
            scrapeStatusText = "补全完成：成功更新 \(updated) / \(targets.count) 部作品。"
            isBatchScraping = false
        }
    }

    private var storageBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("已用空间")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeTokens.textSecondary)
                Spacer()
                Text(StorageBreakdown.format(breakdown.totalBytes))
                    .font(.system(size: 18, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(ThemeTokens.textPrimary)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .animation(reduceMotion ? .none : .snappy(duration: 0.45), value: breakdown.totalBytes)
            }

            // 3 段式比例条：本地漫画蓝 / 临时解压缓存橙 / 封面缩略图灰 (SPEC v1.3 §5.2)
            GeometryReader { geo in
                HStack(spacing: 2) {
                    if breakdown.totalBytes == 0 {
                        Capsule().fill(ThemeTokens.borderSubtle)
                    } else {
                        Rectangle()
                            .fill(ThemeTokens.accentPrimary)
                            .frame(width: breakdown.localComicsBytes == 0 ? 0 : max(4, geo.size.width * breakdown.localRatio))
                        Rectangle()
                            .fill(ThemeTokens.statusWarning)
                            .frame(width: breakdown.tempCacheBytes == 0 ? 0 : max(4, geo.size.width * breakdown.tempCacheRatio))
                        Rectangle()
                            .fill(ThemeTokens.textMuted)
                            .frame(maxWidth: .infinity)
                    }
                }
                .clipShape(Capsule())
                .animation(reduceMotion ? .none : .snappy(duration: 0.45), value: breakdown.tempCacheBytes)
            }
            .frame(height: 10)

            HStack(spacing: 12) {
                legendDot(color: ThemeTokens.accentPrimary, label: "本地漫画 \(StorageBreakdown.format(breakdown.localComicsBytes))")
                legendDot(color: ThemeTokens.statusWarning, label: "临时缓存 \(StorageBreakdown.format(breakdown.tempCacheBytes))")
                legendDot(color: ThemeTokens.textMuted, label: "缩略图 \(StorageBreakdown.format(breakdown.thumbnailsBytes))")
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(ThemeTokens.textSecondary)

            Button {
                clearCache()
            } label: {
                HStack {
                    if isCleaningCache {
                        ProgressView().tint(.white)
                    }
                    Text("一键清理临时缓存 (\(StorageBreakdown.format(breakdown.tempCacheBytes)))")
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(ThemeTokens.accentPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isCleaningCache)

            if let cleanupBannerText {
                Text(cleanupBannerText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeTokens.statusSuccess)
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).lineLimit(1)
        }
    }

    private func clearCache() {
        isCleaningCache = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let freed = (try? StorageManager.shared.clearTemporaryCache()) ?? 0
            withAnimation(reduceMotion ? .none : .snappy(duration: 0.45)) {
                breakdown = StorageManager.shared.calculateBreakdown()
                cleanupBannerText = "已释放临时缓存 \(StorageBreakdown.format(freed))"
                isCleaningCache = false
            }
            cacheClearedHapticToken += 1
        }
    }
}

struct LocalOfflineDirectoryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderSettings.self) private var settings
    @Query private var allVolumes: [ComicVolume]
    @State private var files = StorageManager.shared.listLocalComicFiles()
    @State private var activeVolume: ComicVolume?
    @State private var offlineService = OfflineSuperResolutionService.shared

    var body: some View {
        List {
            if offlineService.isRunning {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "sparkles")
                                .foregroundStyle(ThemeTokens.readerAccentAI)
                            Text("正在离线超分：\(offlineService.currentVolumeTitle)")
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                            Text("\(offlineService.currentPageDone)/\(offlineService.currentPageTotal)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ThemeTokens.textSecondary)
                        }
                        ProgressView(value: offlineService.overallProgress)
                            .tint(ThemeTokens.readerAccentAI)
                    }
                    .padding(.vertical, 2)
                }
            }

            if files.isEmpty {
                Text("本地离线目录暂无导入的归档文件。")
                    .foregroundStyle(ThemeTokens.textSecondary)
            } else {
                ForEach(files, id: \.self) { url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let matched = matchedVolume(for: url)
                    let isUpscaled = OfflineSuperResolutionService.isOfflineUpscaled(at: url)
                    Button {
                        openCachedFile(url, matched: matched)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.zipper")
                                .foregroundStyle(ThemeTokens.accentPrimary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(displayTitle(for: url, matched: matched))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(ThemeTokens.textPrimary)
                                        .lineLimit(2)
                                    if isUpscaled {
                                        PillBadge(
                                            text: "AI HD",
                                            foreground: ThemeTokens.readerAccentAI,
                                            background: ThemeTokens.readerAccentAI.opacity(0.12)
                                        )
                                    }
                                }
                                Text("\(url.lastPathComponent) · \(StorageBreakdown.format(Int64(size)))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(ThemeTokens.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(ThemeTokens.accentPrimary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if !isUpscaled && !offlineService.isRunning {
                            Button {
                                offlineService.startBatchConversion(
                                    targetURLs: [url],
                                    strength: settings.aiStrength,
                                    preserveScreentone: settings.preserveScreentone,
                                    volumes: allVolumes,
                                    modelContext: modelContext
                                )
                            } label: {
                                Label("离线超分", systemImage: "sparkles")
                            }
                            .tint(ThemeTokens.readerAccentAI)
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        let url = files[idx]
                        try? FileManager.default.removeItem(at: url)
                        if let matched = matchedVolume(for: url) {
                            matched.localCachePath = nil
                        }
                    }
                    try? modelContext.save()
                    files = StorageManager.shared.listLocalComicFiles()
                }
            }
        }
        .navigationTitle("本地离线目录管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            files = StorageManager.shared.listLocalComicFiles()
        }
        .onChange(of: offlineService.completedInBatch) { _, _ in
            files = StorageManager.shared.listLocalComicFiles()
        }
        .fullScreenCover(item: $activeVolume) { volume in
            ImmersiveReaderView(volume: volume)
        }
    }

    private func matchedVolume(for url: URL) -> ComicVolume? {
        let name = url.lastPathComponent
        return allVolumes.first { vol in
            guard let p = vol.localCachePath else { return false }
            return p == url.path || (p as NSString).lastPathComponent == name
        }
    }

    private func displayTitle(for url: URL, matched: ComicVolume?) -> String {
        if let matched {
            if let seriesTitle = matched.series?.title, !seriesTitle.isEmpty {
                return "\(seriesTitle) · \(matched.title)"
            }
            return matched.title
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private func openCachedFile(_ url: URL, matched: ComicVolume?) {
        if let matched {
            matched.localCachePath = url.path
            try? modelContext.save()
            activeVolume = matched
            return
        }

        let format = (try? ArchiveEntryFilter.sniffFormat(at: url).displayFormatTag) ?? url.pathExtension.uppercased()
        var pageCount = 1
        if let reader = try? ZipArchiveReader(url: url), reader.pageCount > 0 {
            pageCount = reader.pageCount
        } else if let reader = try? PDFArchiveReader(url: url), reader.pageCount > 0 {
            pageCount = reader.pageCount
        } else if let reader = try? RarArchiveReader(url: url), reader.pageCount > 0 {
            pageCount = reader.pageCount
        }
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        activeVolume = ComicVolume(
            title: url.deletingPathExtension().lastPathComponent,
            volumeNumber: 1,
            fileFormat: format,
            fileSizeBytes: size,
            localCachePath: url.path,
            totalPages: pageCount,
            currentPage: 1
        )
    }
}

struct TapZoneSettingsView: View {
    @Environment(ReaderSettings.self) private var settings

    var body: some View {
        @Bindable var bindableSettings = settings

        Form {
            Section("热区预设（3×3 九宫格）") {
                Picker("翻页热区", selection: $bindableSettings.tapZonePreset) {
                    ForEach(TapZonePreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.inline)
            }
            Section("合规提示") {
                Text("严格遵循 App Store Guideline 2.5.9，不劫持系统音量键翻页。")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }
        }
        .navigationTitle("默认翻页与热区")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AISuperResSettingsView: View {
    @Query private var allVolumes: [ComicVolume]
    @State private var modelManager = ModelDownloadManager.shared
    @State private var offlineService = OfflineSuperResolutionService.shared
    @State private var showModelImporter = false
    @State private var statusMessage: String?

    private var customInstalledModelIDs: [String] {
        let presetIDs = Set(AIModelPreset.catalog.map(\.id))
        return modelManager.installedModelIDs.filter { !presetIDs.contains($0) }.sorted()
    }

    var body: some View {
        Form {
            Section("当前推理后端") {
                HStack {
                    Text("生效引擎")
                    Spacer()
                    PillBadge(
                        text: modelManager.activeModelDisplayName,
                        foreground: modelManager.isModelInstalled ? ThemeTokens.readerAccentAI : ThemeTokens.accentPrimary,
                        background: (modelManager.isModelInstalled ? ThemeTokens.readerAccentAI : ThemeTokens.accentPrimary).opacity(0.12)
                    )
                }
                LabeledContent("运行模式", value: modelManager.isModelInstalled ? "Core ML · Neural Engine 优先" : "轻量 Core Image 保网点增强")
                Picker("下载节点", selection: $modelManager.selectedMirror) {
                    ForEach(AIModelMirror.allCases) { mirror in
                        Text(mirror.displayName).tag(mirror)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                NavigationLink {
                    OfflineSuperResolutionView()
                } label: {
                    HStack {
                        Label("本地文件全量离线超分", systemImage: "bolt.shield.fill")
                            .foregroundStyle(ThemeTokens.textPrimary)
                        Spacer()
                        if offlineService.isRunning {
                            Text("转换中 \(offlineService.currentVolumeIndex)/\(offlineService.totalVolumesInBatch)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(ThemeTokens.readerAccentAI)
                        } else if offlineService.pendingCount > 0 {
                            Text("\(offlineService.pendingCount) 卷待转换")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(ThemeTokens.textSecondary)
                        } else if offlineService.completedCount > 0 {
                            Text("全部已超分")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ThemeTokens.statusSuccess)
                        } else {
                            Text("暂无本地文件")
                                .font(.caption)
                                .foregroundStyle(ThemeTokens.textMuted)
                        }
                    }
                }
            } header: {
                Text("离线全量转换（免实时端侧计算）")
            } footer: {
                Text("提前将本地 CBZ/ZIP/PDF/CBR 逐页超分并原子替换原文件，阅读时自动跳过实时 AI 计算，零等待、更省电。")
            }

            if modelManager.isModelInstalled {
                Section {
                    Toggle("自动黑白 / 彩页双模型路由", isOn: $modelManager.autoColorRoutingEnabled)

                    if modelManager.autoColorRoutingEnabled {
                        let installedSorted = modelManager.installedModelIDs.sorted()
                        Picker("黑白漫画页模型", selection: Binding(
                            get: { modelManager.bwModelID ?? "" },
                            set: { modelManager.bwModelID = $0.isEmpty ? nil : $0 }
                        )) {
                            Text("跟随当前生效引擎").tag("")
                            ForEach(installedSorted, id: \.self) { id in
                                Text(modelManager.displayName(for: id)).tag(id)
                            }
                        }

                        Picker("彩色插画页模型", selection: Binding(
                            get: { modelManager.colorModelID ?? "" },
                            set: { modelManager.colorModelID = $0.isEmpty ? nil : $0 }
                        )) {
                            Text("跟随当前生效引擎").tag("")
                            ForEach(installedSorted, id: \.self) { id in
                                Text(modelManager.displayName(for: id)).tag(id)
                            }
                        }
                    }
                } header: {
                    Text("混合图库智能路由")
                } footer: {
                    Text("开启后将在推理前毫秒级判定页面色彩：黑白漫画正文自动路由至黑白专用模型，彩色封面/插页自动路由至彩漫模型。")
                }
            }

            ForEach(AIModelCategory.allCases) { category in
                let presets = AIModelPreset.catalog.filter { $0.category == category }
                Section {
                    ForEach(presets) { preset in
                        modelPresetRow(preset)
                    }
                } header: {
                    Text(category.sectionTitle)
                } footer: {
                    if category == .colorIllustration {
                        Text("所有模型均为 FP16 小瓦片 Core ML 权重，下载完成后自动在端侧编译，离线可用、零云端费用。")
                    }
                }
            }

            if !customInstalledModelIDs.isEmpty {
                Section("已导入的自定义模型") {
                    ForEach(customInstalledModelIDs, id: \.self) { id in
                        let isActive = modelManager.activeModelID == id
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(id)
                                    .font(.system(size: 14, weight: .semibold))
                                Text(StorageBreakdown.format(modelManager.installedSizeBytes(for: id)))
                                    .font(.caption)
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }
                            Spacer()
                            if isActive {
                                Label("使用中", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ThemeTokens.statusSuccess)
                            } else {
                                Button("启用") {
                                    modelManager.selectActiveModel(id: id)
                                    statusMessage = "已切换至自定义模型：\(id)"
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button(role: .destructive) {
                                try? modelManager.removeModel(id: id)
                                statusMessage = "已删除模型：\(id)"
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 6)
                        }
                    }
                }
            }

            Section("手动导入") {
                Button {
                    showModelImporter = true
                } label: {
                    Label("从「文件」导入 .mlpackage / .mlmodelc / .zip", systemImage: "square.and.arrow.down")
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }
        }
        .navigationTitle("端侧 AI 超分引擎")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            modelManager.refreshStatus()
            offlineService.refreshLocalFiles(volumes: allVolumes)
        }
        .fileImporter(
            isPresented: $showModelImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                Task {
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    do {
                        try await modelManager.installModel(from: url)
                        await MainActor.run {
                            statusMessage = "模型编译安装成功，阅读器已切换至 Neural Engine Core ML 推理。"
                        }
                    } catch {
                        await MainActor.run {
                            statusMessage = "模型导入失败：\(error.localizedDescription)"
                        }
                    }
                }
            case .failure(let error):
                statusMessage = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func modelPresetRow(_ preset: AIModelPreset) -> some View {
        let isInstalled = modelManager.installedModelIDs.contains(preset.id)
        let isActive = modelManager.activeModelID == preset.id
        let stage = modelManager.downloadStages[preset.id]

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preset.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textPrimary)
                        PillBadge(
                            text: preset.badge,
                            foreground: ThemeTokens.readerAccentAI,
                            background: ThemeTokens.readerAccentAI.opacity(0.12)
                        )
                    }
                    Text(preset.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeTokens.textSecondary)
                    let sizeLabel = isInstalled
                        ? "已安装 · \(StorageBreakdown.format(modelManager.installedSizeBytes(for: preset.id)))"
                        : "约 \(preset.formattedSize)"
                    Text(preset.license.isEmpty ? sizeLabel : "\(sizeLabel) · 许可：\(preset.license)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.textMuted)
                }

                Spacer(minLength: 8)

                if stage != nil {
                    Button("取消", role: .destructive) {
                        modelManager.cancelDownload(modelID: preset.id)
                        statusMessage = "已取消下载 \(preset.displayName)"
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if isInstalled {
                    HStack(spacing: 8) {
                        if isActive {
                            Label("使用中", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ThemeTokens.statusSuccess)
                        } else {
                            Button("启用") {
                                modelManager.selectActiveModel(id: preset.id)
                                statusMessage = "已切换为：\(preset.displayName)"
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button(role: .destructive) {
                            try? modelManager.removeModel(id: preset.id)
                            statusMessage = "已移除模型：\(preset.displayName)"
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Button("下载") {
                        statusMessage = nil
                        modelManager.downloadAndInstall(preset: preset) { result in
                            switch result {
                            case .success:
                                statusMessage = "\(preset.displayName) 安装成功，已自动启用。"
                            case .failure(let err):
                                statusMessage = "\(preset.displayName) 下载失败：\(err.localizedDescription)"
                            }
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(ThemeTokens.accentPrimary)
                    .controlSize(.small)
                }
            }

            if let stage {
                switch stage {
                case .downloading(let progress):
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress)
                            .tint(ThemeTokens.accentPrimary)
                        Text("正在下载 \(Int((progress * 100).rounded()))%...")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                case .compiling:
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.75)
                        Text("正在解压并编译 Core ML 模型...")
                            .font(.caption2)
                            .foregroundStyle(ThemeTokens.readerAccentAI)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct OfflineSuperResolutionView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderSettings.self) private var settings
    @Query private var allVolumes: [ComicVolume]
    @State private var service = OfflineSuperResolutionService.shared
    @State private var modelManager = ModelDownloadManager.shared

    var body: some View {
        @Bindable var bindableSettings = settings
        @Bindable var bindableService = service

        List {
            Section {
                HStack {
                    Text("当前超分引擎")
                    Spacer()
                    PillBadge(
                        text: modelManager.isDualModelAutoRoutingActive ? "自动路由 · 黑白/彩页双模型" : modelManager.activeModelDisplayName,
                        foreground: ThemeTokens.readerAccentAI,
                        background: ThemeTokens.readerAccentAI.opacity(0.12)
                    )
                }

                if modelManager.isDualModelAutoRoutingActive {
                    LabeledContent("黑白页模型", value: modelManager.displayName(for: modelManager.bwModelID))
                        .font(.caption)
                    LabeledContent("彩色页模型", value: modelManager.displayName(for: modelManager.colorModelID))
                        .font(.caption)
                }

                Picker("输出图片格式", selection: $bindableService.outputFormat) {
                    ForEach(OfflineUpscaleOutputFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .disabled(service.isRunning)

                Picker("增强强度", selection: $bindableSettings.aiStrength) {
                    ForEach(AISuperResStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(service.isRunning)

                Toggle("保留漫画网点（仅增强不放大）", isOn: $bindableSettings.preserveScreentone)
                    .disabled(service.isRunning)
            } header: {
                Text("转换参数")
            } footer: {
                Text("转换后将以原子方式替换本地原文件并写入已超分标记；云端源文件不受影响，中途取消不会损坏原文件。")
            }

            Section("批量转换控制") {
                if service.isRunning {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("总进度：第 \(service.currentVolumeIndex) / \(service.totalVolumesInBatch) 卷")
                                .font(.system(size: 14, weight: .semibold))
                                .monospacedDigit()
                            Spacer()
                            Text("\(Int((service.overallProgress * 100).rounded()))%")
                                .font(.system(size: 14, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(ThemeTokens.readerAccentAI)
                        }
                        ProgressView(value: service.overallProgress)
                            .tint(ThemeTokens.readerAccentAI)

                        if !service.currentVolumeTitle.isEmpty {
                            HStack {
                                Text(service.currentVolumeTitle)
                                    .font(.caption)
                                    .foregroundStyle(ThemeTokens.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Text("第 \(service.currentPageDone) / \(service.currentPageTotal) 页")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }
                            if service.currentPageTotal > 0 {
                                ProgressView(value: Double(service.currentPageDone), total: Double(service.currentPageTotal))
                                    .tint(ThemeTokens.accentPrimary)
                            }
                        }

                        if let pauseReason = service.pauseReason {
                            Text(pauseReason)
                                .font(.caption)
                                .foregroundStyle(ThemeTokens.statusWarning)
                        }

                        HStack(spacing: 10) {
                            Button {
                                if service.isPaused {
                                    service.resume()
                                } else {
                                    service.pause()
                                }
                            } label: {
                                Label(service.isPaused ? "继续" : "暂停", systemImage: service.isPaused ? "play.fill" : "pause.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                service.cancel()
                            } label: {
                                Label("取消", systemImage: "xmark.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        service.startBatchConversion(
                            strength: settings.aiStrength,
                            preserveScreentone: settings.preserveScreentone,
                            volumes: allVolumes,
                            modelContext: modelContext
                        )
                    } label: {
                        HStack {
                            Image(systemName: "sparkles")
                            Text(service.pendingCount > 0
                                 ? "一键转换全部未超分文件（\(service.pendingCount) 卷）"
                                 : "所有本地文件均已超分")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ThemeTokens.readerAccentAI)
                    .disabled(service.pendingCount == 0)
                }

                if let banner = service.statusBanner {
                    Text(banner)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            Section("本地文件清单（共 \(service.items.count) 卷 · 已超分 \(service.completedCount) 卷）") {
                if service.items.isEmpty {
                    Text("本地离线目录暂无可转换的漫画文件。")
                        .foregroundStyle(ThemeTokens.textSecondary)
                } else {
                    ForEach(service.items) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.displayTitle)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                    .lineLimit(2)

                                switch item.status {
                                case .pending:
                                    Text("待转换 · \(StorageBreakdown.format(item.fileSizeBytes))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeTokens.textSecondary)
                                case .converting(let done, let total):
                                    Text(total > 0 ? "转换中 \(done)/\(total) 页..." : "正在准备归档...")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeTokens.readerAccentAI)
                                case .completed(let marker, let newSize):
                                    Text("已超分 · \(marker.modelDisplayName) · \(marker.outputFormat.shortBadge) · \(StorageBreakdown.format(newSize))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeTokens.statusSuccess)
                                case .failed(let msg):
                                    Text("失败：\(msg)")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                }
                            }

                            Spacer(minLength: 8)

                            if case .converting = item.status {
                                ProgressView().scaleEffect(0.8)
                            } else if !service.isRunning {
                                Button(item.status.isCompleted ? "重转" : "转换") {
                                    service.startBatchConversion(
                                        targetURLs: [item.fileURL],
                                        forceReconvert: item.status.isCompleted,
                                        strength: settings.aiStrength,
                                        preserveScreentone: settings.preserveScreentone,
                                        volumes: allVolumes,
                                        modelContext: modelContext
                                    )
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("本地全量离线超分")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            modelManager.refreshStatus()
            service.refreshLocalFiles(volumes: allVolumes)
        }
    }
}

import SwiftUI
import SwiftData

/// 04 作品详情页（浅色极简风：模糊头图、ComicInfo 胶囊、主操作栏、折叠简介、卷列表）
struct ComicDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Bindable var series: ComicSeries
    let onOpenVolume: (ComicVolume) -> Void

    @State private var isSummaryExpanded = false
    @State private var sortAscending = true
    @State private var isBatchManaging = false
    @State private var selectedVolumeIDs: Set<UUID> = []
    @State private var showCollectionSheet = false
    @State private var newCollectionName = ""

    private var displayedVolumes: [ComicVolume] {
        let sorted = series.sortedVolumes
        return sortAscending ? sorted : sorted.reversed()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroHeader
                primaryActionBar
                    .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                summaryCard
                    .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                volumesSection
                    .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            }
            .padding(.bottom, 32)
        }
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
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
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(ThemeTokens.textPrimary)
                }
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
            }

            Button {
                for vol in series.volumes where vol.localCachePath == nil {
                    vol.localCachePath = "/cache/\(vol.id.uuidString).\(vol.fileFormat.lowercased())"
                }
                try? modelContext.save()
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(ThemeTokens.textPrimary)
                    .frame(width: 46, height: 46)
                    .lightSurfaceCard(cornerRadius: 23)
            }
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

            Text(series.summary.isEmpty ? "暂无作品简介（支持自动解析压缩包内的 ComicInfo.xml 元数据）。" : series.summary)
                .font(.system(size: 14))
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(isSummaryExpanded ? nil : 3)
                .lineSpacing(3)

            if series.summary.count > 60 {
                Button(isSummaryExpanded ? "收起简介" : "展开全部") {
                    withAnimation(.snappy) { isSummaryExpanded.toggle() }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ThemeTokens.accentPrimary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lightSurfaceCard()
    }

    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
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

                Button(isBatchManaging ? "完成" : "批量管理") {
                    withAnimation {
                        isBatchManaging.toggle()
                        if !isBatchManaging { selectedVolumeIDs.removeAll() }
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemeTokens.accentPrimary)
            }

            VStack(spacing: 0) {
                ForEach(Array(displayedVolumes.enumerated()), id: \.element.id) { idx, volume in
                    volumeRow(volume)
                    if idx < displayedVolumes.count - 1 {
                        Divider().padding(.leading, 68)
                    }
                }
            }
            .lightSurfaceCard()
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
                        Text("\(volume.totalPages) 页 · \(volume.formattedFileSize) · \(volume.fileFormat)")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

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

                VolumeCacheStatusIcon(state: volume.cacheState)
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

            if volume.localCachePath != nil {
                Button(role: .destructive) {
                    volume.localCachePath = nil
                    try? modelContext.save()
                } label: {
                    Label("清理本卷缓存", systemImage: "trash")
                }
            }
        }
    }
}

import SwiftUI
import SwiftData

/// 外部漫画元数据搜索与匹配弹窗（Bangumi 番组计划优先 + AniList 兜底）
struct MetadataMatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Bindable var series: ComicSeries

    @State private var query: String = ""
    @State private var provider: MetadataSourceProvider = .auto
    @State private var replaceCover: Bool = false
    @State private var isSearching = false
    @State private var applyingID: String?
    @State private var candidates: [MetadataCandidate] = []
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 搜索栏 + 数据源切换 + 封面替换开关
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(ThemeTokens.textMuted)
                            TextField("输入漫画名称搜索（中/日/英）", text: $query)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit { performSearch() }
                            if !query.isEmpty {
                                Button {
                                    query = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(ThemeTokens.textMuted)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button("搜索") {
                            performSearch()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(ThemeTokens.accentPrimary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack {
                        Picker("数据源", selection: $provider) {
                            ForEach(MetadataSourceProvider.allCases) { p in
                                Text(p.shortName).tag(p)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: provider) { _, _ in
                            performSearch()
                        }
                    }

                    Toggle(isOn: $replaceCover) {
                        Text("同时用外部高清封面替换当前封面")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    .tint(ThemeTokens.accentPrimary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(ThemeTokens.surfaceCard)

                Divider()

                // 候选结果列表
                if isSearching {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在从 \(provider.shortName) 检索元数据...")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 32))
                            .foregroundStyle(ThemeTokens.statusWarning)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重试") { performSearch() }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ThemeTokens.accentPrimary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 34))
                            .foregroundStyle(ThemeTokens.textMuted)
                        Text("未找到匹配的漫画条目")
                            .font(.headline)
                            .foregroundStyle(ThemeTokens.textPrimary)
                        Text("可尝试缩短关键词、去除副标题，或切换 Bangumi / AniList 数据源。")
                            .font(.caption)
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(candidates) { item in
                                candidateRow(item)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .background(ThemeTokens.canvasBase)
            .navigationTitle("刮削漫画元数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if query.isEmpty {
                    query = MangaTitleCleaner.clean(series.title)
                }
                replaceCover = !series.hasValidCover
                AppLogger.info(.metadata, "MetadataMatchSheet opened series='\(series.title)' query='\(query)' replaceCover=\(replaceCover)")
                performSearch()
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
    }

    private func candidateRow(_ item: MetadataCandidate) -> some View {
        Button {
            applyCandidate(item)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let urlStr = item.coverURL, let url = URL(string: urlStr) {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                Rectangle()
                                    .fill(ThemeTokens.canvasBase)
                                    .overlay {
                                        Image(systemName: "book.closed")
                                            .foregroundStyle(ThemeTokens.textMuted)
                                    }
                            }
                        }
                    } else {
                        Rectangle()
                            .fill(ThemeTokens.canvasBase)
                            .overlay {
                                Image(systemName: "book.closed")
                                    .foregroundStyle(ThemeTokens.textMuted)
                            }
                    }
                }
                .frame(width: 64, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Spacer()

                        Text(item.provider.shortName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ThemeTokens.accentPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ThemeTokens.accentPrimary.opacity(0.12), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if let orig = item.originalTitle, !orig.isEmpty {
                        Text(orig)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeTokens.textMuted)
                            .lineLimit(1)
                    }

                    HStack(spacing: 8) {
                        if let year = item.releaseYear, year > 0 {
                            Text("\(year)年")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ThemeTokens.textSecondary)
                        }
                        if let score = item.score, score > 0 {
                            Text(String(format: "★ %.1f", score))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.orange)
                        }
                        if let author = item.author, !author.isEmpty {
                            Text(author)
                                .font(.system(size: 11))
                                .foregroundStyle(ThemeTokens.textSecondary)
                                .lineLimit(1)
                        }
                    }

                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeTokens.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    if applyingID == item.id {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.75)
                            Text("正在写入元数据...")
                                .font(.caption2)
                                .foregroundStyle(ThemeTokens.accentPrimary)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(12)
            .lightSurfaceCard()
        }
        .buttonStyle(.plain)
        .disabled(applyingID != nil)
    }

    private func performSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        let selectedProvider = provider
        AppLogger.info(.metadata, "MetadataMatchSheet performSearch query='\(q)' provider=\(selectedProvider.shortName)")

        searchTask = Task {
            do {
                let list = try await MetadataScraperService.shared.search(query: q, provider: selectedProvider)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    candidates = list
                    isSearching = false
                }
            } catch is CancellationError {
                AppLogger.debug(.metadata, "MetadataMatchSheet search cancelled query='\(q)'")
                return
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.error(.metadata, "MetadataMatchSheet search UI error query='\(q)'", error: error)
                await MainActor.run {
                    candidates = []
                    errorMessage = "检索失败：\(error.localizedDescription)"
                    isSearching = false
                }
            }
        }
    }

    private func applyCandidate(_ item: MetadataCandidate) {
        applyingID = item.id
        let shouldReplaceCover = replaceCover
        Task {
            await MetadataScraperService.shared.apply(
                candidate: item,
                to: series,
                replaceCover: shouldReplaceCover,
                context: modelContext
            )
            await MainActor.run {
                applyingID = nil
                dismiss()
            }
        }
    }
}

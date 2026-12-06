import SwiftUI
import SwiftData

/// 作品详情页关联 Bangumi / AniList 追踪条目弹窗 (SPEC v1.2 §3.1)
struct TrackingBindSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let series: ComicSeries
    let existingBindings: [TrackingBinding]
    let onBound: (TrackingBinding) -> Void

    @State private var selectedProvider: TrackingProvider = .bangumi
    @State private var query = ""
    @State private var isSearching = false
    @State private var candidates: [MetadataCandidate] = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Picker("追踪平台", selection: $selectedProvider) {
                        ForEach(TrackingProvider.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedProvider) { _, _ in
                        performSearch()
                    }

                    HStack(spacing: 8) {
                        TextField("输入作品名搜索条目", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { performSearch() }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button("搜索") { performSearch() }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(ThemeTokens.accentPrimary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if TrackingAuthService.shared.loadCredential(for: selectedProvider) == nil {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                            Text("当前尚未登录 \(selectedProvider.displayName)，绑定后请前往「设置 → 第三方进度追踪」完成授权即可自动同步。")
                        }
                        .font(.caption)
                        .foregroundStyle(ThemeTokens.statusWarning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .background(ThemeTokens.surfaceCard)

                Divider()

                if isSearching {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索 \(selectedProvider.displayName) 条目...")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(spacing: 8) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.textSecondary)
                        Button("重试") { performSearch() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    Text("未找到匹配条目，请调整关键词后重试。")
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(candidates) { item in
                                Button {
                                    bind(candidate: item)
                                } label: {
                                    HStack(alignment: .top, spacing: 12) {
                                        if let urlStr = item.coverURL, let url = URL(string: urlStr) {
                                            AsyncImage(url: url) { phase in
                                                if case .success(let img) = phase {
                                                    img.resizable().scaledToFill()
                                                } else {
                                                    Color.gray.opacity(0.15)
                                                }
                                            }
                                            .frame(width: 54, height: 76)
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(ThemeTokens.textPrimary)
                                                .lineLimit(2)
                                            if let orig = item.originalTitle, !orig.isEmpty {
                                                Text(orig)
                                                    .font(.caption)
                                                    .foregroundStyle(ThemeTokens.textMuted)
                                                    .lineLimit(1)
                                            }
                                            HStack(spacing: 8) {
                                                if let year = item.releaseYear {
                                                    Text("\(year)年").font(.caption2).foregroundStyle(ThemeTokens.textSecondary)
                                                }
                                                if let score = item.score, score > 0 {
                                                    Text(String(format: "★ %.1f", score))
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(.orange)
                                                }
                                                Text("ID: \(item.subjectID)")
                                                    .font(.caption2)
                                                    .foregroundStyle(ThemeTokens.textMuted)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "link.badge.plus")
                                            .foregroundStyle(ThemeTokens.accentPrimary)
                                    }
                                    .padding(12)
                                    .lightSurfaceCard()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .background(ThemeTokens.canvasBase)
            .navigationTitle("关联进度追踪")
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
                performSearch()
            }
        }
    }

    private func performSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        let targetProvider = selectedProvider.metadataProvider

        Task {
            do {
                let results = try await MetadataScraperService.shared.search(query: q, provider: targetProvider)
                await MainActor.run {
                    candidates = results
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    candidates = []
                    errorMessage = error.localizedDescription
                    isSearching = false
                }
            }
        }
    }

    private func bind(candidate: MetadataCandidate) {
        let providerRaw = selectedProvider.rawValue
        let binding: TrackingBinding
        if let existing = existingBindings.first(where: { $0.provider == providerRaw }) {
            existing.remoteSubjectID = String(candidate.subjectID)
            existing.remoteTitle = candidate.title
            existing.remoteScore = candidate.score
            binding = existing
        } else {
            let newBinding = TrackingBinding(
                provider: selectedProvider,
                remoteSubjectID: String(candidate.subjectID),
                remoteTitle: candidate.title,
                remoteScore: candidate.score,
                series: series
            )
            modelContext.insert(newBinding)
            binding = newBinding
        }
        TrackingSyncService.shared.clearAutoBindDismissed(seriesID: series.id, provider: selectedProvider)
        try? modelContext.save()
        onBound(binding)
        dismiss()
    }
}

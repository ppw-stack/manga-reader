import Foundation
import SwiftData

public struct PendingTrackingSyncItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let provider: TrackingProvider
    public let subjectID: String
    public let progress: Int
    public let isCompleted: Bool
    public let enqueuedAt: Date

    public init(
        provider: TrackingProvider,
        subjectID: String,
        progress: Int,
        isCompleted: Bool,
        enqueuedAt: Date = Date()
    ) {
        self.id = "\(provider.rawValue)_\(subjectID)"
        self.provider = provider
        self.subjectID = subjectID
        self.progress = max(0, progress)
        self.isCompleted = isCompleted
        self.enqueuedAt = enqueuedAt
    }
}

/// 离线待同步轻量队列（联网或手动刷新时自动重试，不弹窗打断阅读，SPEC v1.2 §7）
public final class TrackingRetryQueue: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? StorageManager.shared.rootDirectory.appendingPathComponent("tracking_retry_queue.json")
    }

    public func loadAll() -> [PendingTrackingSyncItem] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let items = try? JSONDecoder().decode([PendingTrackingSyncItem].self, from: data) else {
            return []
        }
        return items
    }

    public func enqueue(_ item: PendingTrackingSyncItem) {
        lock.lock(); defer { lock.unlock() }
        var items = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([PendingTrackingSyncItem].self, from: $0) } ?? []
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            // 仅保留更高进度，遵守防倒退原则
            let prev = items[idx]
            let merged = PendingTrackingSyncItem(
                provider: item.provider,
                subjectID: item.subjectID,
                progress: max(prev.progress, item.progress),
                isCompleted: prev.isCompleted || item.isCompleted
            )
            items[idx] = merged
        } else {
            items.append(item)
        }
        saveLocked(items)
    }

    public func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        var items = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([PendingTrackingSyncItem].self, from: $0) } ?? []
        items.removeAll { $0.id == id }
        saveLocked(items)
    }

    public func clearAll() {
        lock.lock(); defer { lock.unlock() }
        saveLocked([])
    }

    private func saveLocked(_ items: [PendingTrackingSyncItem]) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

public enum TrackingSyncDecision: Sendable, Equatable {
    case pushed(progress: Int)
    case remoteAhead(remoteProgress: Int, localProgress: Int)
    case blockedByPrivacy
    case notAuthorized
    case queuedOffline(reason: String)
}

/// Bangumi / AniList 第三方阅读进度同步服务（防倒退 + 隐私强隔离 + 离线重试队列，SPEC v1.2 §3.1）
public final class TrackingSyncService: @unchecked Sendable {
    public static let shared = TrackingSyncService()

    private static let dismissedAutoBindDefaultsKey = "com.mangareader.tracking.dismissedAutoBind"

    private let session: URLSession
    private let authService: TrackingAuthService
    public let retryQueue: TrackingRetryQueue
    private let defaults: UserDefaults
    private let autoBindLock = NSLock()
    private var autoBindMissKeys = Set<String>()

    public init(
        session: URLSession = .shared,
        authService: TrackingAuthService = .shared,
        retryQueue: TrackingRetryQueue = TrackingRetryQueue(),
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.authService = authService
        self.retryQueue = retryQueue
        self.defaults = defaults
    }

    // MARK: - Automatic Tracking Binding (高置信度自动关联 + 尊重手动解除关联)

    private static func autoBindKey(seriesID: UUID, provider: TrackingProvider) -> String {
        "\(seriesID.uuidString)_\(provider.rawValue)"
    }

    public func markAutoBindDismissed(seriesID: UUID, provider: TrackingProvider) {
        let key = Self.autoBindKey(seriesID: seriesID, provider: provider)
        autoBindLock.lock()
        var set = Set(defaults.stringArray(forKey: Self.dismissedAutoBindDefaultsKey) ?? [])
        set.insert(key)
        defaults.set(Array(set), forKey: Self.dismissedAutoBindDefaultsKey)
        autoBindLock.unlock()
    }

    public func clearAutoBindDismissed(seriesID: UUID, provider: TrackingProvider) {
        let key = Self.autoBindKey(seriesID: seriesID, provider: provider)
        autoBindLock.lock()
        var set = Set(defaults.stringArray(forKey: Self.dismissedAutoBindDefaultsKey) ?? [])
        set.remove(key)
        defaults.set(Array(set), forKey: Self.dismissedAutoBindDefaultsKey)
        autoBindMissKeys.remove(key)
        autoBindLock.unlock()
    }

    public func isAutoBindDismissed(seriesID: UUID, provider: TrackingProvider) -> Bool {
        let key = Self.autoBindKey(seriesID: seriesID, provider: provider)
        autoBindLock.lock()
        defer { autoBindLock.unlock() }
        let set = Set(defaults.stringArray(forKey: Self.dismissedAutoBindDefaultsKey) ?? [])
        return set.contains(key)
    }

    private func hasAutoBindMissedThisSession(key: String) -> Bool {
        autoBindLock.lock()
        defer { autoBindLock.unlock() }
        return autoBindMissKeys.contains(key)
    }

    private func markAutoBindMissedThisSession(key: String) {
        autoBindLock.lock()
        autoBindMissKeys.insert(key)
        autoBindLock.unlock()
    }

    /// 从候选列表中挑选首个高置信度标题匹配条目，防止误绑定
    public static func selectHighConfidenceCandidate(
        forTitle title: String,
        from candidates: [MetadataCandidate]
    ) -> MetadataCandidate? {
        let queryKeywords = MangaTitleCleaner.extractSearchKeywords(from: title)
        guard !queryKeywords.isEmpty else { return nil }
        for candidate in candidates {
            let titles = [candidate.title, candidate.originalTitle].compactMap { $0 } + candidate.aliases
            let matched = queryKeywords.contains { kw in
                MangaTitleCleaner.isHighConfidenceMatch(query: kw, candidateTitles: titles)
            }
            if matched {
                return candidate
            }
        }
        return nil
    }

    /// 刮削元数据选中或自动命中 Bangumi / AniList 条目时，顺手建立进度追踪关联（不覆盖已有绑定、尊重手动解除关联、隐私书架不绑定）
    @MainActor
    @discardableResult
    public func autoBindFromMetadataCandidate(
        _ candidate: MetadataCandidate,
        to series: ComicSeries,
        context: ModelContext
    ) -> TrackingBinding? {
        guard !series.isPrivateVault,
              let provider = TrackingProvider(metadataProvider: candidate.provider),
              !isAutoBindDismissed(seriesID: series.id, provider: provider) else {
            return nil
        }

        let seriesID = series.id
        let allBindings = (try? context.fetch(FetchDescriptor<TrackingBinding>())) ?? []
        if allBindings.contains(where: { $0.series?.id == seriesID && $0.provider == provider.rawValue }) {
            return nil
        }

        let binding = TrackingBinding(
            provider: provider,
            remoteSubjectID: String(candidate.subjectID),
            remoteTitle: candidate.title,
            remoteScore: candidate.score,
            series: series
        )
        context.insert(binding)
        try? context.save()
        AppLogger.info(.tracking, "自动关联成功（来自元数据） provider=\(provider.rawValue) series='\(series.title)' subjectID=\(candidate.subjectID)")
        return binding
    }

    /// 对用户已授权且尚未关联的平台，按作品标题做一次高置信度检索并自动创建追踪绑定
    @MainActor
    @discardableResult
    public func autoBindIfPossible(
        series: ComicSeries,
        incognitoMode: Bool,
        context: ModelContext,
        scraper: MetadataScraperService = .shared
    ) async -> [TrackingBinding] {
        guard !Self.shouldBlockTracking(incognitoMode: incognitoMode, isPrivateVault: series.isPrivateVault) else {
            return []
        }

        let seriesID = series.id
        let existingBindings = ((try? context.fetch(FetchDescriptor<TrackingBinding>())) ?? [])
            .filter { $0.series?.id == seriesID }
        let boundProviders = Set(existingBindings.map(\.provider))

        let pendingProviders = TrackingProvider.allCases.filter { provider in
            guard authService.loadCredential(for: provider) != nil else { return false }
            guard !boundProviders.contains(provider.rawValue) else { return false }
            guard !isAutoBindDismissed(seriesID: seriesID, provider: provider) else { return false }
            let key = Self.autoBindKey(seriesID: seriesID, provider: provider)
            return !hasAutoBindMissedThisSession(key: key)
        }
        guard !pendingProviders.isEmpty else { return [] }

        var created: [TrackingBinding] = []
        for provider in pendingProviders {
            let key = Self.autoBindKey(seriesID: seriesID, provider: provider)
            let candidates: [MetadataCandidate]
            do {
                candidates = try await scraper.search(query: series.title, provider: provider.metadataProvider)
            } catch {
                AppLogger.warning(.tracking, "自动关联检索失败 provider=\(provider.rawValue) series='\(series.title)' err=\(error.localizedDescription)")
                continue
            }

            guard let matched = Self.selectHighConfidenceCandidate(forTitle: series.title, from: candidates) else {
                markAutoBindMissedThisSession(key: key)
                AppLogger.info(.tracking, "自动关联未命中高置信度条目 provider=\(provider.rawValue) series='\(series.title)'")
                continue
            }

            // 异步检索返回后再确认一次未被其他流程并发绑定
            let latestBindings = ((try? context.fetch(FetchDescriptor<TrackingBinding>())) ?? [])
                .filter { $0.series?.id == seriesID }
            guard !latestBindings.contains(where: { $0.provider == provider.rawValue }) else { continue }

            let binding = TrackingBinding(
                provider: provider,
                remoteSubjectID: String(matched.subjectID),
                remoteTitle: matched.title,
                remoteScore: matched.score,
                series: series
            )
            context.insert(binding)
            created.append(binding)
            AppLogger.info(.tracking, "自动关联成功 provider=\(provider.rawValue) series='\(series.title)' subjectID=\(matched.subjectID)")
        }

        if !created.isEmpty {
            try? context.save()
        }
        return created
    }

    /// 隐私强隔离判定：无痕模式或隐私书架严禁发出任何第三方追踪网络请求
    public static func shouldBlockTracking(incognitoMode: Bool, isPrivateVault: Bool) -> Bool {
        incognitoMode || isPrivateVault
    }

    /// 防倒退判定：远端已读进度高于本地时严禁覆盖远端
    public static func isRemoteAhead(localProgress: Int, remoteProgress: Int) -> Bool {
        remoteProgress > localProgress
    }

    /// 计算本地系列的已读最高卷数与是否全部读完
    public static func computeLocalProgress(for series: ComicSeries) -> (completedVolumeCount: Int, isFullyCompleted: Bool) {
        let sorted = series.sortedVolumes
        guard !sorted.isEmpty else { return (0, false) }
        let readVolumes = sorted.filter(\.isRead)
        let highestReadNumber = readVolumes.map { Int($0.volumeNumber.rounded(.down)) }.max() ?? 0
        let count = max(readVolumes.count, highestReadNumber)
        let allRead = readVolumes.count == sorted.count
        return (count, allRead)
    }

    /// 同步单个绑定到远端（带隐私守卫、防倒退校验与失败自动入队）
    public func syncBinding(
        provider: TrackingProvider,
        subjectID: String,
        localProgress: Int,
        isCompleted: Bool,
        incognitoMode: Bool,
        isPrivateVault: Bool,
        allowQueueOnFailure: Bool = true
    ) async -> TrackingSyncDecision {
        // 1. 隐私铁律：无痕模式或隐私书架绝对零网络请求
        if Self.shouldBlockTracking(incognitoMode: incognitoMode, isPrivateVault: isPrivateVault) {
            return .blockedByPrivacy
        }

        guard let cred = authService.loadCredential(for: provider) else {
            return .notAuthorized
        }

        do {
            // 2. 先查远端进度执行防倒退校验
            if let remoteProgress = try await fetchRemoteProgress(provider: provider, subjectID: subjectID, credential: cred),
               Self.isRemoteAhead(localProgress: localProgress, remoteProgress: remoteProgress) {
                return .remoteAhead(remoteProgress: remoteProgress, localProgress: localProgress)
            }

            // 3. 推送本地进度到远端
            try await pushProgress(
                provider: provider,
                subjectID: subjectID,
                progress: localProgress,
                isCompleted: isCompleted,
                credential: cred
            )
            retryQueue.remove(id: "\(provider.rawValue)_\(subjectID)")
            return .pushed(progress: localProgress)
        } catch {
            AppLogger.error(.tracking, "Tracking push failed provider=\(provider.rawValue) subjectID=\(subjectID)", error: error)
            if allowQueueOnFailure {
                retryQueue.enqueue(
                    PendingTrackingSyncItem(
                        provider: provider,
                        subjectID: subjectID,
                        progress: localProgress,
                        isCompleted: isCompleted
                    )
                )
            }
            return .queuedOffline(reason: error.localizedDescription)
        }
    }

    /// 查询远端已读进度（供绑定时或详情页拉取远端进度使用）
    public func fetchRemoteProgress(
        provider: TrackingProvider,
        subjectID: String
    ) async throws -> Int? {
        guard let cred = authService.loadCredential(for: provider) else { return nil }
        return try await fetchRemoteProgress(provider: provider, subjectID: subjectID, credential: cred)
    }

    /// 刷新离线待同步重试队列
    @discardableResult
    public func flushPendingQueue() async -> Int {
        let items = retryQueue.loadAll()
        var succeeded = 0
        for item in items {
            let decision = await syncBinding(
                provider: item.provider,
                subjectID: item.subjectID,
                localProgress: item.progress,
                isCompleted: item.isCompleted,
                incognitoMode: false,
                isPrivateVault: false,
                allowQueueOnFailure: false
            )
            if case .pushed = decision {
                succeeded += 1
            } else if case .remoteAhead = decision {
                retryQueue.remove(id: item.id)
            }
        }
        return succeeded
    }

    // MARK: - Provider API Implementation

    public static func parseBangumiCollectionProgress(from data: Data) -> Int? {
        struct CollectionDTO: Decodable {
            let vol_status: Int?
            let ep_status: Int?
        }
        guard let dto = try? JSONDecoder().decode(CollectionDTO.self, from: data) else { return nil }
        return max(dto.vol_status ?? 0, dto.ep_status ?? 0)
    }

    public static func parseAniListMediaProgress(from data: Data) -> Int? {
        struct Resp: Decodable {
            struct DataObj: Decodable {
                struct Media: Decodable {
                    struct Entry: Decodable {
                        let progressVolumes: Int?
                        let progress: Int?
                    }
                    let mediaListEntry: Entry?
                }
                let Media: Media?
            }
            let data: DataObj?
        }
        guard let dto = try? JSONDecoder().decode(Resp.self, from: data),
              let entry = dto.data?.Media?.mediaListEntry else {
            return nil
        }
        return max(entry.progressVolumes ?? 0, entry.progress ?? 0)
    }

    private func fetchRemoteProgress(
        provider: TrackingProvider,
        subjectID: String,
        credential: TrackingCredential
    ) async throws -> Int? {
        switch provider {
        case .bangumi:
            guard let encodedUser = credential.username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://api.bgm.tv/v0/users/\(encodedUser)/collections/\(subjectID)") else {
                return nil
            }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "GET"
            req.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue(TrackingAuthService.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 404 {
                return 0 // 尚未收藏该条目
            }
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw TrackingAuthError.httpError((resp as? HTTPURLResponse)?.statusCode ?? 500)
            }
            return Self.parseBangumiCollectionProgress(from: data)

        case .anilist:
            guard let mediaId = Int(subjectID),
                  let url = URL(string: "https://graphql.anilist.co") else {
                return nil
            }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(TrackingAuthService.userAgent, forHTTPHeaderField: "User-Agent")
            let query = """
            query ($mediaId: Int) {
              Media(id: $mediaId, type: MANGA) {
                mediaListEntry { progress progressVolumes status }
              }
            }
            """
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "query": query,
                "variables": ["mediaId": mediaId]
            ])
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw TrackingAuthError.httpError((resp as? HTTPURLResponse)?.statusCode ?? 500)
            }
            return Self.parseAniListMediaProgress(from: data)
        }
    }

    private func pushProgress(
        provider: TrackingProvider,
        subjectID: String,
        progress: Int,
        isCompleted: Bool,
        credential: TrackingCredential
    ) async throws {
        switch provider {
        case .bangumi:
            guard let url = URL(string: "https://api.bgm.tv/v0/users/-/collections/\(subjectID)") else {
                throw TrackingAuthError.invalidResponse("URL 无效")
            }
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.httpMethod = "POST"
            req.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(TrackingAuthService.userAgent, forHTTPHeaderField: "User-Agent")
            // Bangumi: type 2 = 读过, 3 = 在读
            let payload: [String: Any] = [
                "type": isCompleted ? 2 : 3,
                "vol_status": max(0, progress)
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw TrackingAuthError.invalidResponse("无响应")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw TrackingAuthError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                throw TrackingAuthError.httpError(http.statusCode)
            }

        case .anilist:
            guard let mediaId = Int(subjectID),
                  let url = URL(string: "https://graphql.anilist.co") else {
                throw TrackingAuthError.invalidResponse("条目 ID 无效")
            }
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.httpMethod = "POST"
            req.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(TrackingAuthService.userAgent, forHTTPHeaderField: "User-Agent")
            let mutation = """
            mutation ($mediaId: Int, $progressVolumes: Int, $status: MediaListStatus) {
              SaveMediaListEntry(mediaId: $mediaId, progressVolumes: $progressVolumes, status: $status) {
                id progressVolumes status
              }
            }
            """
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "query": mutation,
                "variables": [
                    "mediaId": mediaId,
                    "progressVolumes": max(0, progress),
                    "status": isCompleted ? "COMPLETED" : "CURRENT"
                ]
            ])
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw TrackingAuthError.invalidResponse("无响应")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw TrackingAuthError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                throw TrackingAuthError.httpError(http.statusCode)
            }
        }
    }
}

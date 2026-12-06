import XCTest
import SwiftData
@testable import MangaReaderCore

final class TrackingSyncTests: XCTestCase {
    func testPrivacyGuardBlocksIncognitoAndPrivateVaultWithoutNetwork() async {
        XCTAssertTrue(TrackingSyncService.shouldBlockTracking(incognitoMode: true, isPrivateVault: false))
        XCTAssertTrue(TrackingSyncService.shouldBlockTracking(incognitoMode: false, isPrivateVault: true))
        XCTAssertFalse(TrackingSyncService.shouldBlockTracking(incognitoMode: false, isPrivateVault: false))

        let service = TrackingSyncService()
        let d1 = await service.syncBinding(
            provider: .bangumi,
            subjectID: "305429",
            localProgress: 3,
            isCompleted: false,
            incognitoMode: true,
            isPrivateVault: false
        )
        XCTAssertEqual(d1, .blockedByPrivacy)

        let d2 = await service.syncBinding(
            provider: .anilist,
            subjectID: "118586",
            localProgress: 3,
            isCompleted: false,
            incognitoMode: false,
            isPrivateVault: true
        )
        XCTAssertEqual(d2, .blockedByPrivacy)
    }

    func testAntiRegressionAndOfflineRetryQueue() throws {
        XCTAssertTrue(TrackingSyncService.isRemoteAhead(localProgress: 2, remoteProgress: 5))
        XCTAssertFalse(TrackingSyncService.isRemoteAhead(localProgress: 5, remoteProgress: 5))
        XCTAssertFalse(TrackingSyncService.isRemoteAhead(localProgress: 6, remoteProgress: 5))

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("tracking_queue_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let queue = TrackingRetryQueue(fileURL: tempFile)
        queue.enqueue(PendingTrackingSyncItem(provider: .bangumi, subjectID: "305429", progress: 4, isCompleted: false))
        // 同条目更低进度入队时，不得倒退覆盖已入队的高进度
        queue.enqueue(PendingTrackingSyncItem(provider: .bangumi, subjectID: "305429", progress: 2, isCompleted: false))
        let loaded = queue.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].progress, 4)

        queue.remove(id: loaded[0].id)
        XCTAssertTrue(queue.loadAll().isEmpty)
    }

    func testCredentialSerializationOAuthURLAndProgressParsing() throws {
        let cred = TrackingCredential(
            provider: .bangumi,
            accessToken: "bgm_tok_123",
            refreshToken: "bgm_ref_456",
            username: "reader",
            nickname: "漫画读者"
        )
        let decoded = try TrackingCredential.fromJSONString(try cred.toJSONString())
        XCTAssertEqual(decoded, cred)
        XCTAssertEqual(decoded.displayAccountName, "漫画读者 (@reader)")

        // Bangumi 直接使用个人访问令牌，不再构造 OAuth 网页授权地址
        XCTAssertNil(TrackingAuthService.buildOAuthAuthorizeURL(provider: .bangumi, clientID: "cid123"))

        let callback = URL(string: "mangareader://oauth/tracking#access_token=anilist_abc&token_type=Bearer")!
        XCTAssertEqual(TrackingAuthService.extractAccessTokenFromCallback(callback), "anilist_abc")

        let bgmJSON = Data(#"{"vol_status": 7, "ep_status": 3}"#.utf8)
        XCTAssertEqual(TrackingSyncService.parseBangumiCollectionProgress(from: bgmJSON), 7)

        let alJSON = Data(#"{"data":{"Media":{"mediaListEntry":{"progress":12,"progressVolumes":5}}}}"#.utf8)
        XCTAssertEqual(TrackingSyncService.parseAniListMediaProgress(from: alJSON), 12)
    }

    func testHighConfidenceAutoBindCandidateSelection() {
        let unrelated = MetadataCandidate(
            id: "bgm_1",
            provider: .bangumi,
            subjectID: 1,
            title: "完全不相关的作品",
            originalTitle: "Unrelated Work",
            aliases: [],
            author: nil,
            summary: "",
            tags: [],
            coverURL: nil,
            isOngoing: nil,
            score: 7.0
        )
        let exact = MetadataCandidate(
            id: "bgm_305429",
            provider: .bangumi,
            subjectID: 305429,
            title: "葬送的芙莉莲",
            originalTitle: "葬送のフリーレン",
            aliases: ["Frieren"],
            author: "山田钟人",
            summary: "",
            tags: [],
            coverURL: nil,
            isOngoing: true,
            score: 8.6
        )

        XCTAssertEqual(
            TrackingSyncService.selectHighConfidenceCandidate(
                forTitle: "[某汉化组] 葬送的芙莉莲 (1-12)",
                from: [unrelated, exact]
            )?.subjectID,
            305429
        )
        XCTAssertNil(
            TrackingSyncService.selectHighConfidenceCandidate(
                forTitle: "海贼王",
                from: [unrelated, exact]
            )
        )
    }

    @MainActor
    func testAutoBindFromMetadataRespectsPrivacyExistingAndDismissed() throws {
        let schema = Schema([ComicSeries.self, ComicVolume.self, TrackingBinding.self, SmartCollection.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext

        let suite = "TrackingSyncTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = TrackingSyncService(defaults: defaults)

        let series = ComicSeries(title: "葬送的芙莉莲")
        context.insert(series)

        let bgmCandidate = MetadataCandidate(
            id: "bgm_305429",
            provider: .bangumi,
            subjectID: 305429,
            title: "葬送的芙莉莲",
            originalTitle: "葬送のフリーレン",
            aliases: [],
            author: nil,
            summary: "",
            tags: [],
            coverURL: nil,
            isOngoing: true,
            score: 8.6
        )
        let mdCandidate = MetadataCandidate(
            id: "md_99",
            provider: .mangadex,
            subjectID: 99,
            title: "Frieren",
            originalTitle: nil,
            aliases: [],
            author: nil,
            summary: "",
            tags: [],
            coverURL: nil,
            isOngoing: true,
            score: nil
        )

        // MangaDex 不支持追踪，不创建绑定
        XCTAssertNil(service.autoBindFromMetadataCandidate(mdCandidate, to: series, context: context))

        // Bangumi 自动创建绑定
        let created = try XCTUnwrap(service.autoBindFromMetadataCandidate(bgmCandidate, to: series, context: context))
        XCTAssertEqual(created.providerEnum, .bangumi)
        XCTAssertEqual(created.remoteSubjectID, "305429")
        XCTAssertEqual(created.remoteScore, 8.6)

        // 已有绑定时不覆盖
        let secondCandidate = MetadataCandidate(
            id: "bgm_999",
            provider: .bangumi,
            subjectID: 999,
            title: "葬送的芙莉莲 剧场版",
            originalTitle: nil,
            aliases: [],
            author: nil,
            summary: "",
            tags: [],
            coverURL: nil,
            isOngoing: false,
            score: 7.5
        )
        XCTAssertNil(service.autoBindFromMetadataCandidate(secondCandidate, to: series, context: context))

        // 手动解除关联后不再自动绑回；清除标记后恢复允许
        context.delete(created)
        try context.save()
        service.markAutoBindDismissed(seriesID: series.id, provider: .bangumi)
        XCTAssertNil(service.autoBindFromMetadataCandidate(bgmCandidate, to: series, context: context))

        service.clearAutoBindDismissed(seriesID: series.id, provider: .bangumi)
        XCTAssertNotNil(service.autoBindFromMetadataCandidate(bgmCandidate, to: series, context: context))

        // 隐私书架绝不自动绑定
        let privateSeries = ComicSeries(title: "葬送的芙莉莲", isPrivateVault: true)
        context.insert(privateSeries)
        XCTAssertNil(service.autoBindFromMetadataCandidate(bgmCandidate, to: privateSeries, context: context))
    }
}

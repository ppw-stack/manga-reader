import XCTest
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

        let bgmAuthURL = try XCTUnwrap(TrackingAuthService.buildOAuthAuthorizeURL(provider: .bangumi, clientID: "cid123"))
        XCTAssertTrue(bgmAuthURL.absoluteString.contains("https://bgm.tv/oauth/authorize"))
        XCTAssertTrue(bgmAuthURL.absoluteString.contains("client_id=cid123"))

        let callback = URL(string: "mangareader://oauth/tracking#access_token=anilist_abc&token_type=Bearer")!
        XCTAssertEqual(TrackingAuthService.extractAccessTokenFromCallback(callback), "anilist_abc")

        let bgmJSON = Data(#"{"vol_status": 7, "ep_status": 3}"#.utf8)
        XCTAssertEqual(TrackingSyncService.parseBangumiCollectionProgress(from: bgmJSON), 7)

        let alJSON = Data(#"{"data":{"Media":{"mediaListEntry":{"progress":12,"progressVolumes":5}}}}"#.utf8)
        XCTAssertEqual(TrackingSyncService.parseAniListMediaProgress(from: alJSON), 12)
    }
}

import XCTest
@testable import MangaReaderCore

/// Bangumi / AniList OAuth 回调路由与手动令牌粘贴解析
final class TrackingAuthCallbackTests: XCTestCase {
    private final class InMemorySecretStore: TrackingSecretStore, @unchecked Sendable {
        private var storage: [String: String] = [:]
        private let lock = NSLock()

        func saveSecret(_ secret: String, forAccount account: String) throws {
            lock.lock(); defer { lock.unlock() }
            storage[account] = secret
        }

        func loadSecret(forAccount account: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            return storage[account]
        }

        func deleteSecret(forAccount account: String) {
            lock.lock(); defer { lock.unlock() }
            storage[account] = nil
        }
    }

    private func makeDefaults() -> (UserDefaults, () -> Void) {
        let suite = "TrackingAuthCallbackTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    // MARK: - 授权地址与令牌解析

    func testAniListAuthorizeURLUsesImplicitGrant() throws {
        let url = try XCTUnwrap(TrackingAuthService.buildOAuthAuthorizeURL(provider: .anilist, clientID: " 12345 "))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(url.host, "anilist.co")
        XCTAssertEqual(items.first(where: { $0.name == "client_id" })?.value, "12345")
        XCTAssertEqual(items.first(where: { $0.name == "response_type" })?.value, "token")
        XCTAssertNil(TrackingAuthService.buildOAuthAuthorizeURL(provider: .anilist, clientID: "   "))
    }

    func testPastedInputExtractionHandlesURLFragmentQueryAndBareToken() {
        XCTAssertEqual(
            TrackingAuthService.extractAccessToken(fromPastedInput: "mangareader://oauth/tracking#access_token=abc.def&token_type=Bearer"),
            "abc.def"
        )
        XCTAssertEqual(
            TrackingAuthService.extractAccessToken(fromPastedInput: "  access_token=xyz123&token_type=Bearer  "),
            "xyz123"
        )
        XCTAssertEqual(
            TrackingAuthService.extractAccessToken(fromPastedInput: "https://anilist.co/api/v2/oauth/pin?access_token=q1"),
            "q1"
        )
        XCTAssertEqual(TrackingAuthService.extractAccessToken(fromPastedInput: "\n eyJa.b.c \n"), "eyJa.b.c")
        XCTAssertNil(TrackingAuthService.extractAccessToken(fromPastedInput: "   "))
        XCTAssertNil(TrackingAuthService.extractAccessToken(fromPastedInput: "not a token with spaces"))
        XCTAssertNil(TrackingAuthService.extractAccessToken(fromPastedInput: "access_token="))
    }

    // MARK: - 回调路由

    @MainActor
    func testIncomingCallbackResumesPendingAuthorization() async throws {
        let service = TrackingAuthService(session: .shared, keychain: InMemorySecretStore(), defaults: makeDefaults().0)
        async let callback: URL = try await service.awaitCallback(provider: .anilist) { true }
        // async let 的子任务可能尚未登记回调，先等登记完成再投递
        while !(service.hasPendingCallbackForTesting) { await Task.yield() }

        let incoming = URL(string: "taka://oauth/tracking#access_token=tok_from_safari")!
        let result = await service.handleIncomingCallback(incoming)

        XCTAssertEqual(result, .resumedPendingSession)
        let received = try await callback
        XCTAssertEqual(received, incoming)
    }

    @MainActor
    func testAwaitCallbackFailsWhenAuthorizationPageCannotStart() async {
        let service = TrackingAuthService(session: .shared, keychain: InMemorySecretStore(), defaults: makeDefaults().0)
        do {
            _ = try await service.awaitCallback(provider: .anilist) { false }
            XCTFail("Expected failure when the authorization page cannot be opened")
        } catch {
            XCTAssertTrue("\(error)".contains("无法打开授权页"))
        }
    }

    @MainActor
    func testSecondCallbackAfterFirstIsNotDoubleResumed() async throws {
        let service = TrackingAuthService(session: .shared, keychain: InMemorySecretStore(), defaults: makeDefaults().0)
        async let callback: URL = try await service.awaitCallback(provider: .anilist) { true }
        while !(service.hasPendingCallbackForTesting) { await Task.yield() }

        _ = await service.handleIncomingCallback(URL(string: "mangareader://oauth/tracking#access_token=first")!)
        // 重复到达的回调不能再恢复同一个续体；此时没有待处理的授权，会走「直接登录」分支
        let second = await service.handleIncomingCallback(URL(string: "mangareader://oauth/tracking?code=bgm_code")!)

        let received = try await callback
        XCTAssertEqual(received.absoluteString, "mangareader://oauth/tracking#access_token=first")
        XCTAssertEqual(second, .ignored)
    }

    func testIncomingCallbackWithoutPendingSessionSavesAniListCredential() async throws {
        MockTrackingAuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "graphql.anilist.co")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer anilist_jwt")
            // URLProtocol 中请求体以 stream 形式暴露
            let bodyData: Data
            if let body = request.httpBody {
                bodyData = body
            } else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                defer { buffer.deallocate() }
                while stream.hasBytesAvailable {
                    let read = stream.read(buffer, maxLength: 4096)
                    guard read > 0 else { break }
                    data.append(buffer, count: read)
                }
                bodyData = data
            } else {
                bodyData = Data()
            }
            let body = try JSONSerialization.jsonObject(with: bodyData) as? [String: String]
            XCTAssertTrue(body?["query"]?.contains("Viewer") == true)
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":{"Viewer":{"id":42,"name":"reader"}}}"#.utf8))
        }
        defer { MockTrackingAuthURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockTrackingAuthURLProtocol.self]
        let store = InMemorySecretStore()
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let service = TrackingAuthService(session: URLSession(configuration: configuration), keychain: store, defaults: defaults)
        service.saveLastUsedClientID("777", for: .anilist)

        let result = await service.handleIncomingCallback(
            URL(string: "mangareader://oauth/tracking#access_token=anilist_jwt&token_type=Bearer")!
        )

        guard case .credentialSaved(let cred) = result else {
            return XCTFail("Expected credentialSaved, got \(result)")
        }
        XCTAssertEqual(cred.provider, .anilist)
        XCTAssertEqual(cred.username, "reader")
        XCTAssertEqual(cred.clientID, "777")
        XCTAssertEqual(service.loadCredential(for: .anilist), cred)

        // 无 access_token 的回调会被忽略
        let bangumi = await service.handleIncomingCallback(URL(string: "mangareader://oauth/tracking?code=abc")!)
        XCTAssertEqual(bangumi, .ignored)
    }

    func testBangumiPersonalAccessTokenVerificationAndSave() async throws {
        MockTrackingAuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.bgm.tv/v0/me")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bgm_pat_secret_123")
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"id":1001,"username":"bgm_reader","nickname":"番组读者"}"#.utf8))
        }
        defer { MockTrackingAuthURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockTrackingAuthURLProtocol.self]
        let store = InMemorySecretStore()
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let service = TrackingAuthService(session: URLSession(configuration: configuration), keychain: store, defaults: defaults)

        let cred = try await service.verifyAndSaveToken(provider: .bangumi, accessToken: "  bgm_pat_secret_123 \n")
        XCTAssertEqual(cred.provider, .bangumi)
        XCTAssertEqual(cred.accessToken, "bgm_pat_secret_123")
        XCTAssertEqual(cred.username, "bgm_reader")
        XCTAssertEqual(cred.nickname, "番组读者")
        XCTAssertNil(cred.clientID)
        XCTAssertEqual(service.loadCredential(for: .bangumi), cred)
        XCTAssertEqual(TrackingAuthService.bangumiAccessTokenURL.absoluteString, "https://next.bgm.tv/demo/access-token")
        XCTAssertNil(TrackingAuthService.buildOAuthAuthorizeURL(provider: .bangumi, clientID: "any"))
    }

    func testIncomingCallbackIgnoresUnrelatedURLsAndInvalidTokens() async throws {
        MockTrackingAuthURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        defer { MockTrackingAuthURLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockTrackingAuthURLProtocol.self]
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let service = TrackingAuthService(session: URLSession(configuration: configuration), keychain: InMemorySecretStore(), defaults: defaults)

        let other = await service.handleIncomingCallback(URL(string: "https://example.com/?access_token=x")!)
        XCTAssertEqual(other, .ignored)

        let invalid = await service.handleIncomingCallback(URL(string: "mangareader://oauth/tracking#access_token=bad")!)
        guard case .failed = invalid else { return XCTFail("Expected failed, got \(invalid)") }
        XCTAssertNil(service.loadCredential(for: .anilist))
    }

    func testTruncatedAniListJWTIsRejectedBeforeNetwork() async {
        XCTAssertTrue(TrackingAuthService.looksLikeTruncatedJWT("eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9"))
        XCTAssertTrue(TrackingAuthService.looksLikeTruncatedJWT("eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9.eyJhdWQiOiIifQ"))
        XCTAssertFalse(TrackingAuthService.looksLikeTruncatedJWT("eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9.eyJhdWQiOiIifQ.c2lnbmF0dXJl"))
        XCTAssertFalse(TrackingAuthService.looksLikeTruncatedJWT("legacy_opaque_token"))

        MockTrackingAuthURLProtocol.handler = { _ in
            XCTFail("A truncated token must be rejected before any network request")
            throw URLError(.badServerResponse)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockTrackingAuthURLProtocol.self]
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let store = InMemorySecretStore()
        let service = TrackingAuthService(session: URLSession(configuration: configuration), keychain: store, defaults: defaults)

        do {
            _ = try await service.verifyAndSaveToken(provider: .anilist, accessToken: "eyJ0eXAiOiJKV1QiLCJhbGciOiJSUzI1NiJ9\n")
            XCTFail("Expected truncated token to be rejected")
        } catch {
            XCTAssertEqual(error as? TrackingAuthError, .truncatedToken)
            XCTAssertTrue(error.localizedDescription.hasPrefix("令牌不完整"))
        }
        XCTAssertNil(service.loadCredential(for: .anilist))
    }

    func testClientIDMemoryOnlyStoresNonEmptyValues() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let service = TrackingAuthService(session: .shared, keychain: InMemorySecretStore(), defaults: defaults)

        XCTAssertNil(service.loadLastUsedClientID(for: .anilist))
        service.saveLastUsedClientID("  ", for: .anilist)
        XCTAssertNil(service.loadLastUsedClientID(for: .anilist))
        service.saveLastUsedClientID(" 9 ", for: .anilist)
        XCTAssertEqual(service.loadLastUsedClientID(for: .anilist), "9")
        XCTAssertNil(service.loadLastUsedClientID(for: .bangumi))
    }
}

private final class MockTrackingAuthURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

import Foundation
import XCTest
@testable import MangaReaderCore

final class MetadataScraperTests: XCTestCase {
    func testMangaTitleCleanerRemovesNoiseAndPreservesCoreTitle() {
        XCTAssertEqual(
            MangaTitleCleaner.clean("【东立】[荒川弘] 钢之炼金术师 Vol.01-27 完结.cbz"),
            "钢之炼金术师"
        )
        XCTAssertEqual(
            MangaTitleCleaner.clean("[汉化组] 葬送的芙莉莲 第01-13卷 (高画质)"),
            "葬送的芙莉莲"
        )
        XCTAssertEqual(
            MangaTitleCleaner.clean("Berserk_v01-v41_(Digital).zip"),
            "Berserk"
        )
        XCTAssertTrue(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "【台版】葬送的芙莉莲 Vol.1-13",
                candidateTitles: ["葬送的芙莉莲", "葬送のフリーレン"]
            )
        )
        XCTAssertFalse(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "钢之炼金术师",
                candidateTitles: ["进击的巨人", "進撃の巨人"]
            )
        )
    }

    func testBangumiSearchAndDetailParsing() throws {
        let detailJSON = """
        {
          "id": 317333,
          "name": "葬送のフリーレン",
          "name_cn": "葬送的芙莉莲",
          "summary": "打倒魔王之后的勇者一行人的后续物语。",
          "date": "2020-04-28",
          "rating": { "score": 8.6 },
          "images": { "large": "https://lain.bgm.tv/pic/cover/l/test.jpg" },
          "tags": [
            { "name": "漫画", "count": 5000 },
            { "name": "奇幻", "count": 3200 },
            { "name": "治愈", "count": 2100 }
          ],
          "infobox": [
            { "key": "原作", "value": "山田鐘人" },
            { "key": "作画", "value": "アベツカサ" },
            { "key": "连载状态", "value": "连载中" }
          ]
        }
        """
        let item = try BangumiMetadataParser.parseSubjectDetail(Data(detailJSON.utf8))
        XCTAssertEqual(item.title, "葬送的芙莉莲")
        XCTAssertEqual(item.originalTitle, "葬送のフリーレン")
        XCTAssertEqual(item.author, "アベツカサ / 山田鐘人")
        XCTAssertEqual(item.releaseYear, 2020)
        XCTAssertEqual(item.score, 8.6)
        XCTAssertEqual(item.isOngoing, true)
        XCTAssertEqual(item.tags, ["奇幻", "治愈", "2020年"])
        XCTAssertEqual(item.coverURL, "https://lain.bgm.tv/pic/cover/l/test.jpg")
    }

    func testAniListGraphQLParsing() throws {
        let json = """
        {
          "data": {
            "Page": {
              "media": [
                {
                  "id": 30002,
                  "title": { "native": "ベルセルク", "romaji": "Berserk", "english": "Berserk" },
                  "description": "Guts, a former mercenary...<br><br>Dark fantasy.",
                  "coverImage": { "extraLarge": "https://s4.anilist.co/berserk.jpg" },
                  "genres": ["Action", "Dark Fantasy"],
                  "status": "RELEASING",
                  "averageScore": 93,
                  "startDate": { "year": 1989 },
                  "staff": {
                    "edges": [
                      { "role": "Story & Art", "node": { "name": { "full": "Kentaro Miura", "native": "三浦建太郎" } } }
                    ]
                  }
                }
              ]
            }
          }
        }
        """
        let list = try AniListMetadataParser.parseGraphQLResponse(Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].title, "ベルセルク")
        XCTAssertEqual(list[0].originalTitle, "Berserk")
        XCTAssertEqual(list[0].author, "三浦建太郎")
        XCTAssertEqual(list[0].summary, "Guts, a former mercenary...\n\nDark fantasy.")
        XCTAssertEqual(list[0].isOngoing, true)
        XCTAssertEqual(list[0].score, 9.3)
        XCTAssertEqual(list[0].tags, ["Action", "Dark Fantasy", "1989年"])
    }

    func testBangumiAliasesAndParentheticalSubtitleExtraction() throws {
        // 括号内有意义副标题应保留作备选词，噪声标签仍被剔除
        XCTAssertEqual(
            MangaTitleCleaner.extractSearchKeywords(from: "废渊战鬼 (GACHI AKUTA)"),
            ["废渊战鬼", "GACHI AKUTA"]
        )
        XCTAssertEqual(
            MangaTitleCleaner.extractSearchKeywords(from: "葬送的芙莉莲 (完结)"),
            ["葬送的芙莉莲"]
        )

        let searchJSON = """
        {
          "data": [
            {
              "id": 368804,
              "platform": "漫画",
              "name": "ガチアクタ",
              "name_cn": "GACHIAKUTA咔嗒咔嗒",
              "summary": "スラム街...",
              "infobox": [
                {
                  "key": "别名",
                  "value": [
                    { "v": "废渊战鬼" },
                    { "v": "GACHIAKUTA" }
                  ]
                },
                { "key": "作者", "value": "裏那圭" }
              ]
            }
          ]
        }
        """
        let candidates = try BangumiMetadataParser.parseSearchResponse(Data(searchJSON.utf8))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertTrue(candidates[0].aliases.contains("废渊战鬼"))
        let allTitles = [candidates[0].title, candidates[0].originalTitle].compactMap { $0 } + candidates[0].aliases
        XCTAssertTrue(
            MangaTitleCleaner.isHighConfidenceMatch(
                query: "废渊战鬼",
                candidateTitles: allTitles
            )
        )
    }

    func testMangaDexSearchParsingPreferringChineseTitleAndCover() throws {
        let json = """
        {
          "data": [
            {
              "id": "e660da42-375c-4fca-80f1-1afbe5342b8f",
              "attributes": {
                "title": { "ja-ro": "Fool Night" },
                "altTitles": [
                  { "zh": "愚者之夜" },
                  { "ja": "フールナイト" }
                ],
                "description": {
                  "en": "In a dark future...",
                  "zh": "百年前被厚云笼罩的世界。"
                },
                "status": "ongoing",
                "year": 2020,
                "tags": [
                  { "attributes": { "name": { "en": "Sci-Fi", "zh": "科幻" } } },
                  { "attributes": { "name": { "en": "Mystery" } } }
                ]
              },
              "relationships": [
                { "type": "author", "attributes": { "name": "安田佳澄" } },
                { "type": "cover_art", "attributes": { "fileName": "cover1.jpg" } }
              ]
            }
          ]
        }
        """
        let list = try MangaDexMetadataParser.parseSearchResponse(Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].provider, .mangadex)
        XCTAssertEqual(list[0].title, "愚者之夜")
        XCTAssertEqual(list[0].originalTitle, "フールナイト")
        XCTAssertEqual(list[0].author, "安田佳澄")
        XCTAssertEqual(list[0].summary, "百年前被厚云笼罩的世界。")
        XCTAssertEqual(list[0].isOngoing, true)
        XCTAssertEqual(list[0].tags, ["科幻", "Mystery", "2020年"])
        XCTAssertEqual(list[0].coverURL, "https://uploads.mangadex.org/covers/e660da42-375c-4fca-80f1-1afbe5342b8f/cover1.jpg.512.jpg")
    }

    func testProviderSearchesRespectIndependentMinimumHostIntervals() async throws {
        let clock = MetadataTestClock()
        let configuration = MetadataRateLimiterConfiguration(
            minimumRequestIntervalsByHost: [
                "api.bgm.tv": 2,
                "api.mangadex.org": 3,
                "graphql.anilist.co": 4
            ],
            defaultMinimumRequestInterval: 0,
            maximumConcurrentRequestsPerHost: 2,
            maximumRetryCount: 0
        )
        let limiter = MetadataAPIRateLimiter(
            configuration: configuration,
            clock: clock.rateLimiterClock,
            jitter: { 0.5 }
        )
        MockMetadataURLProtocol.setHandler { request in
            metadataResponse(request, body: metadataSuccessData(for: request))
        }
        let session = MockMetadataURLProtocol.makeSession()
        defer {
            session.invalidateAndCancel()
            MockMetadataURLProtocol.reset()
        }
        let service = MetadataScraperService(session: session, rateLimiter: limiter)

        _ = try await service.search(query: "Berserk", provider: .bangumi)
        _ = try await service.search(query: "Berserk", provider: .bangumi)
        _ = try await service.search(query: "Berserk", provider: .mangadex)
        _ = try await service.search(query: "Berserk", provider: .mangadex)
        _ = try await service.search(query: "Berserk", provider: .anilist)
        _ = try await service.search(query: "Berserk", provider: .anilist)

        XCTAssertEqual(clock.sleepDurations, [2, 3, 4])
        XCTAssertEqual(
            MockMetadataURLProtocol.requests.compactMap { $0.url?.host },
            [
                "api.bgm.tv", "api.bgm.tv",
                "api.mangadex.org", "api.mangadex.org",
                "graphql.anilist.co", "graphql.anilist.co"
            ]
        )
    }

    func test429UsesCappedExponentialBackoffAndStopsAtRetryLimit() async throws {
        let clock = MetadataTestClock()
        let configuration = MetadataRateLimiterConfiguration(
            minimumRequestIntervalsByHost: [:],
            defaultMinimumRequestInterval: 0,
            maximumConcurrentRequestsPerHost: 2,
            maximumRetryCount: 2,
            initialRetryBackoff: 2,
            maximumRetryBackoff: 3
        )
        let limiter = MetadataAPIRateLimiter(
            configuration: configuration,
            clock: clock.rateLimiterClock,
            jitter: { 0.5 }
        )
        MockMetadataURLProtocol.setHandler { request in
            metadataResponse(request, statusCode: 429, body: Data("rate limited".utf8))
        }
        let session = MockMetadataURLProtocol.makeSession()
        defer {
            session.invalidateAndCancel()
            MockMetadataURLProtocol.reset()
        }
        let service = MetadataScraperService(session: session, rateLimiter: limiter)

        // 保留 MangaDex 原有行为：最终 429 返回空候选，而不是抛出解析错误。
        let results = try await service.search(query: "Berserk", provider: .mangadex)

        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(MockMetadataURLProtocol.requestCount, 3)
        XCTAssertEqual(clock.sleepDurations, [2, 3])
    }

    func test429HonorsRetryAfterBeforeSuccessfulRetry() async throws {
        let clock = MetadataTestClock()
        let configuration = MetadataRateLimiterConfiguration(
            minimumRequestIntervalsByHost: [:],
            defaultMinimumRequestInterval: 0,
            maximumConcurrentRequestsPerHost: 2,
            maximumRetryCount: 1
        )
        let limiter = MetadataAPIRateLimiter(
            configuration: configuration,
            clock: clock.rateLimiterClock,
            jitter: { 0.5 }
        )
        MockMetadataURLProtocol.setHandler { request in
            if MockMetadataURLProtocol.requestCount == 1 {
                return metadataResponse(
                    request,
                    statusCode: 429,
                    headerFields: ["Retry-After": "2.5"],
                    body: Data("rate limited".utf8)
                )
            }
            return metadataResponse(request, body: metadataSuccessData(for: request))
        }
        let session = MockMetadataURLProtocol.makeSession()
        defer {
            session.invalidateAndCancel()
            MockMetadataURLProtocol.reset()
        }
        let service = MetadataScraperService(session: session, rateLimiter: limiter)

        let results = try await service.search(query: "Berserk", provider: .anilist)

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(MockMetadataURLProtocol.requestCount, 2)
        XCTAssertEqual(clock.sleepDurations, [2.5])
    }

    func testConcurrentRequestsDoNotExceedHostLimit() async throws {
        let clock = MetadataTestClock()
        let configuration = MetadataRateLimiterConfiguration(
            minimumRequestIntervalsByHost: [:],
            defaultMinimumRequestInterval: 0,
            maximumConcurrentRequestsPerHost: 2,
            maximumRetryCount: 0
        )
        let limiter = MetadataAPIRateLimiter(configuration: configuration, clock: clock.rateLimiterClock)
        let firstTwoStarted = DispatchSemaphore(value: 0)
        let finishFirstTwo = DispatchSemaphore(value: 0)
        MockMetadataURLProtocol.setHandler { request in
            if MockMetadataURLProtocol.requestCount <= 2 {
                firstTwoStarted.signal()
                _ = finishFirstTwo.wait(timeout: .now() + 2)
            }
            return metadataResponse(request)
        }
        let session = MockMetadataURLProtocol.makeSession()
        defer {
            for _ in 0..<4 { finishFirstTwo.signal() }
            session.invalidateAndCancel()
            MockMetadataURLProtocol.reset()
        }
        let request = URLRequest(url: URL(string: "https://api.mangadex.org/manga")!)
        let tasks = (0..<4).map { _ in
            Task { try await limiter.data(for: request, using: session) }
        }

        XCTAssertEqual(firstTwoStarted.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(firstTwoStarted.wait(timeout: .now() + 2), .success)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(MockMetadataURLProtocol.requestCount, 2)

        finishFirstTwo.signal()
        finishFirstTwo.signal()
        for task in tasks {
            _ = try await task.value
        }
        XCTAssertEqual(MockMetadataURLProtocol.requestCount, 4)
    }

    func testCancellationWhileWaitingForConcurrencyPermit() async throws {
        let clock = MetadataTestClock()
        let configuration = MetadataRateLimiterConfiguration(
            minimumRequestIntervalsByHost: [:],
            defaultMinimumRequestInterval: 0,
            maximumConcurrentRequestsPerHost: 1,
            maximumRetryCount: 0
        )
        let limiter = MetadataAPIRateLimiter(configuration: configuration, clock: clock.rateLimiterClock)
        let firstRequestStarted = DispatchSemaphore(value: 0)
        let finishFirstRequest = DispatchSemaphore(value: 0)
        MockMetadataURLProtocol.setHandler { request in
            firstRequestStarted.signal()
            _ = finishFirstRequest.wait(timeout: .now() + 2)
            return metadataResponse(request)
        }
        let session = MockMetadataURLProtocol.makeSession()
        defer {
            finishFirstRequest.signal()
            session.invalidateAndCancel()
            MockMetadataURLProtocol.reset()
        }
        let request = URLRequest(url: URL(string: "https://api.mangadex.org/manga")!)
        let firstTask = Task { try await limiter.data(for: request, using: session) }
        XCTAssertEqual(firstRequestStarted.wait(timeout: .now() + 2), .success)

        let waitingTask = Task { try await limiter.data(for: request, using: session) }
        for _ in 0..<5 { await Task.yield() }
        waitingTask.cancel()

        do {
            _ = try await waitingTask.value
            XCTFail("Expected cancellation while waiting for a concurrency permit")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(MockMetadataURLProtocol.requestCount, 1)

        finishFirstRequest.signal()
        _ = try await firstTask.value
    }
}

private final class MetadataTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentTime: TimeInterval = 0
    private var recordedSleeps: [TimeInterval] = []

    var rateLimiterClock: MetadataRateLimiterClock {
        MetadataRateLimiterClock(
            now: { self.now() },
            sleep: { seconds in try await self.sleep(seconds) }
        )
    }

    var sleepDurations: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSleeps
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentTime
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        recordSleep(seconds)
        try Task.checkCancellation()
    }

    private func recordSleep(_ seconds: TimeInterval) {
        lock.lock()
        recordedSleeps.append(seconds)
        currentTime += seconds
        lock.unlock()
    }
}

private final class MockMetadataURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    nonisolated(unsafe) private static var storedHandler: Handler?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedRequests: [URLRequest] = []

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests.count
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    static func setHandler(_ handler: @escaping Handler) {
        lock.lock()
        storedHandler = handler
        storedRequests = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        storedHandler = nil
        storedRequests = []
        lock.unlock()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMetadataURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.storedRequests.append(request)
        let handler = Self.storedHandler
        Self.lock.unlock()

        // URLSession 可能串行调用 startLoading；独立执行才能真实覆盖并发许可。
        DispatchQueue.global().async {
            guard let handler else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try handler(self.request)
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}

private func metadataResponse(
    _ request: URLRequest,
    statusCode: Int = 200,
    headerFields: [String: String]? = nil,
    body: Data = Data()
) -> (HTTPURLResponse, Data) {
    let response = HTTPURLResponse(
        url: request.url!,
        statusCode: statusCode,
        httpVersion: nil,
        headerFields: headerFields
    )!
    return (response, body)
}

private func metadataSuccessData(for request: URLRequest) -> Data {
    switch request.url?.host {
    case "api.bgm.tv":
        return Data(#"{"data":[{"id":1,"name":"Berserk"}]}"#.utf8)
    case "api.mangadex.org":
        return Data(#"{"data":[{"id":"mdx-1","attributes":{"title":{"en":"Berserk"}}}]}"#.utf8)
    case "graphql.anilist.co":
        return Data(#"{"data":{"Page":{"media":[{"id":1,"title":{"english":"Berserk"}}]}}}"#.utf8)
    default:
        return Data()
    }
}

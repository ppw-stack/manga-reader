import XCTest
@testable import MangaReaderCore

final class KavitaClientTests: XCTestCase {
    func testAddressNormalizerHandlesBareIPAndTrailingSlashes() {
        XCTAssertEqual(KavitaAddressNormalizer.normalize("192.168.1.10:5000"), "http://192.168.1.10:5000")
        XCTAssertEqual(KavitaAddressNormalizer.normalize("http://192.168.1.10:5000///"), "http://192.168.1.10:5000")
        XCTAssertEqual(KavitaAddressNormalizer.normalize(" https://kavita.example.com/ "), "https://kavita.example.com")
        XCTAssertEqual(KavitaAddressNormalizer.normalize(""), "")
    }

    func testKavitaURLCodecRoundTripAllRoutes() {
        let sid = UUID()

        let r0 = KavitaRoute.libraries(sourceID: sid)
        XCTAssertEqual(KavitaURLCodec.parse(KavitaURLCodec.makeURL(r0)), r0)

        let r1 = KavitaRoute.library(sourceID: sid, libraryId: 3)
        XCTAssertEqual(KavitaURLCodec.parse(KavitaURLCodec.makeURL(r1)), r1)

        let r2 = KavitaRoute.series(sourceID: sid, libraryId: 3, seriesId: 42)
        XCTAssertEqual(KavitaURLCodec.parse(KavitaURLCodec.makeURL(r2)), r2)

        let r3 = KavitaRoute.chapter(sourceID: sid, libraryId: 3, seriesId: 42, volumeId: 7, chapterId: 99, pages: 184)
        XCTAssertEqual(KavitaURLCodec.parse(KavitaURLCodec.makeURL(r3)), r3)

        XCTAssertNil(KavitaURLCodec.parse("https://example.com/not-kavita"))
        XCTAssertNil(KavitaURLCodec.parse("kavita://not-a-uuid/libraries"))
    }

    func testCredentialSerializationAndProgressMapping() throws {
        let cred = KavitaCredential(
            serverURL: "192.168.1.20:5000/",
            apiKey: "kavita-secret-key",
            jwtToken: "eyJhbGciOiJIUzI1NiJ9.payload.sig",
            refreshToken: "refresh-123",
            username: "reader"
        )
        XCTAssertEqual(cred.serverURL, "http://192.168.1.20:5000")

        let json = try cred.toJSONString()
        let decoded = try KavitaCredential.fromJSONString(json)
        XCTAssertEqual(decoded, cred)

        // 进度换算（本地 1-based <-> Kavita 0-based / 完成态 totalPages）
        XCTAssertEqual(KavitaProgressMapper.toKavitaPageNum(localPage: 1, totalPages: 24), 0)
        XCTAssertEqual(KavitaProgressMapper.toKavitaPageNum(localPage: 10, totalPages: 24), 9)
        XCTAssertEqual(KavitaProgressMapper.toKavitaPageNum(localPage: 24, totalPages: 24), 24)

        XCTAssertEqual(KavitaProgressMapper.toLocalPage(kavitaPageNum: 0, totalPages: 24), 1)
        XCTAssertEqual(KavitaProgressMapper.toLocalPage(kavitaPageNum: 9, totalPages: 24), 10)
        XCTAssertEqual(KavitaProgressMapper.toLocalPage(kavitaPageNum: 24, totalPages: 24), 24)
    }

    func testKavitaDTODecoding() throws {
        let volumesJSON = """
        [
          {
            "id": 10,
            "name": "Vol. 1",
            "number": 1,
            "pages": 120,
            "pagesRead": 30,
            "chapters": [
              {
                "id": 101,
                "number": "1",
                "titleName": "第一话 启程",
                "pages": 60,
                "pagesRead": 30,
                "volumeId": 10
              }
            ]
          }
        ]
        """
        let volumes = try JSONDecoder().decode([KavitaVolumeDTO].self, from: Data(volumesJSON.utf8))
        XCTAssertEqual(volumes.count, 1)
        XCTAssertEqual(volumes[0].chapters?.first?.id, 101)
        XCTAssertEqual(volumes[0].chapters?.first?.displayTitle, "第一话 启程")
        XCTAssertEqual(volumes[0].chapters?.first?.pages, 60)

        let metaJSON = """
        {
          "summary": "<p>一段关于星际旅行的故事<br/>第二行</p>",
          "writers": [],
          "pencillers": [{"id": 2, "name": "荒川弘"}],
          "genres": [{"id": 1, "title": "科幻"}, {"id": 2, "title": null}],
          "tags": [{"id": 9, "title": "完结"}],
          "publicationStatus": 2,
          "releaseYear": 2024
        }
        """
        let meta = try JSONDecoder().decode(KavitaSeriesMetadataDTO.self, from: Data(metaJSON.utf8))
        XCTAssertEqual(meta.resolvedAuthor, "荒川弘")
        XCTAssertEqual(meta.cleanedSummary, "一段关于星际旅行的故事\n第二行")
        XCTAssertEqual(meta.resolvedTags, ["科幻", "完结", "2024年"])
        XCTAssertEqual(meta.isOngoingStatus, false)

        // Kavita 哨兵卷号（-100000 / 100000）过滤与排序
        let sentinelJSON = """
        [
          {
            "id": 3, "name": "Specials", "number": 100000, "minNumber": 100000,
            "chapters": [{"id": 301, "number": "-100000", "titleName": "番外篇", "pages": 12, "isSpecial": true}]
          },
          {
            "id": 2, "name": "Vol. 2", "number": 2, "minNumber": 2,
            "chapters": [{"id": 201, "number": "-100000", "pages": 180}]
          },
          {
            "id": 1, "name": "Vol. 1", "number": 1, "minNumber": 1,
            "chapters": [{"id": 101, "number": "-100000", "pages": 190}]
          }
        ]
        """
        let decodedSentinels = try JSONDecoder().decode([KavitaVolumeDTO].self, from: Data(sentinelJSON.utf8))
        let sortedSentinels = decodedSentinels.sorted { lhs, rhs in
            let lr = lhs.sortRank
            let rr = rhs.sortRank
            if lr.0 != rr.0 { return lr.0 < rr.0 }
            return lr.1 < rr.1
        }
        XCTAssertEqual(sortedSentinels.map(\.id), [1, 2, 3])
        XCTAssertNil(sortedSentinels[0].sortedChapters.first?.validChapterNumber)
        XCTAssertEqual(sortedSentinels[0].validVolumeNumber, 1)
    }

    func testAPIKeyAuthenticationUsesTakaPluginName() async throws {
        MockKavitaAuthURLProtocol.handler = { request in
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            XCTAssertEqual(components?.path, "/api/Plugin/authenticate")
            XCTAssertEqual(
                components?.queryItems?.first(where: { $0.name == "pluginName" })?.value,
                "Taka"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "secret")

            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let data = Data(#"{"token":"jwt-token","refreshToken":"refresh-token","username":"reader"}"#.utf8)
            return (response, data)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockKavitaAuthURLProtocol.self]
        let client = KavitaClient(session: URLSession(configuration: configuration))
        let credential = try await client.authenticateWithAPIKey(
            serverURL: "https://kavita.example.com",
            apiKey: "secret"
        )

        XCTAssertEqual(credential.jwtToken, "jwt-token")
        XCTAssertEqual(credential.refreshToken, "refresh-token")
        XCTAssertEqual(credential.username, "reader")
    }
}

private final class MockKavitaAuthURLProtocol: URLProtocol {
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

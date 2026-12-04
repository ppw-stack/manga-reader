import XCTest
@testable import MangaReaderCore

final class GuangYaPanTests: XCTestCase {

    func testURLCodecWithChineseFilenames() throws {
        let sourceID = UUID()
        let encoded = GuangYaPanURLCodec.makeURL(sourceID: sourceID, fileID: "1234567890123456789", fileName: "咒术回战 Vol.01.cbz")
        let parsed = try XCTUnwrap(GuangYaPanURLCodec.parse(encoded))
        XCTAssertEqual(parsed.sourceID, sourceID)
        XCTAssertEqual(parsed.fileID, "1234567890123456789")
        XCTAssertEqual(parsed.fileName, "咒术回战 Vol.01.cbz")

        let rootURL = GuangYaPanURLCodec.makeURL(sourceID: sourceID, fileID: "")
        let parsedRoot = try XCTUnwrap(GuangYaPanURLCodec.parse(rootURL))
        XCTAssertEqual(parsedRoot.fileID, "")
    }

    func testCredentialSerializationAndJWTExpiration() throws {
        // 构造带 exp=1893456000 的伪 JWT
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString()
        let payload = Data(#"{"sub":"u1","exp":1893456000,"aud":"al9eLEtLE7_pp8GR"}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let fakeJWT = "\(header).\(payload).sig"

        let cred = GuangYaPanCredential(
            accessToken: fakeJWT,
            refreshToken: "rt_abc",
            deviceID: "dev123",
            expiresAt: 0,
            clientID: GuangYaPanAuthService.clientIDMac,
            isClientMode: true
        )
        XCTAssertEqual(cred.effectiveExpiresAt, 1893456000)

        let json = try cred.toJSONString()
        let decoded = try GuangYaPanCredential.fromJSONString(json)
        XCTAssertEqual(decoded, cred)
    }

    func testQRPollParsingPhoneNormalizationAndQRRender() throws {
        let session = GuangYaPanQRSession(
            deviceID: "dev1",
            deviceCode: "dc1",
            verificationURL: "https://account.guangyapan.com/device?code=ABCD",
            userCode: "ABCD",
            clientID: GuangYaPanAuthService.clientIDMac,
            isClientMode: true,
            pollInterval: 2.0
        )

        XCTAssertEqual(GuangYaPanAuthService.parseQRPollPayload(["error": "authorization_pending"], qrSession: session), .pending)
        XCTAssertEqual(GuangYaPanAuthService.parseQRPollPayload(["error": "expired_token"], qrSession: session), .expired)

        let confirmed = GuangYaPanAuthService.parseQRPollPayload([
            "access_token": "at_live",
            "refresh_token": "rt_live",
            "expires_in": 7200
        ], qrSession: session)
        if case .confirmed(let cred) = confirmed {
            XCTAssertEqual(cred.accessToken, "at_live")
            XCTAssertEqual(cred.refreshToken, "rt_live")
            XCTAssertEqual(cred.clientID, GuangYaPanAuthService.clientIDMac)
            XCTAssertTrue(cred.isClientMode)
        } else {
            XCTFail("Expected .confirmed")
        }

        XCTAssertEqual(GuangYaPanAuthService.normalizePhoneNumber("13800138000"), "+86 13800138000")
        XCTAssertEqual(GuangYaPanAuthService.normalizePhoneNumber("+86 13800138000"), "+86 13800138000")

        let qrImg = GuangYaPanAuthService.renderQRCodeImage(from: session.verificationURL)
        XCTAssertNotNil(qrImg)
        XCTAssertGreaterThan(qrImg?.width ?? 0, 100)
    }

    func testFileListAndDownloadURLParsing() throws {
        let sourceID = UUID()
        let listJSON: [String: Any] = [
            "code": 0,
            "data": [
                "total": 3,
                "list": [
                    ["fileId": "1001", "fileName": "漫画收藏", "fileSize": 0, "resType": 2],
                    ["fileId": "1002", "fileName": "Vol.01.cbz", "fileSize": 158000000, "resType": 1],
                    ["fileId": "1003", "fileName": ".DS_Store", "fileSize": 6148, "resType": 1]
                ]
            ]
        ]

        let (items, total) = try GuangYaPanClient.parseFileListResponse(listJSON, sourceID: sourceID)
        XCTAssertEqual(total, 3)
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[0].name, "漫画收藏")
        XCTAssertFalse(items[1].isDirectory)
        XCTAssertEqual(items[1].fileFormat, "CBZ")

        let linkJSON: [String: Any] = [
            "code": 0,
            "data": ["signedURL": "https://cdn.guangyapan.com/download/abc?sig=123", "urlDuration": 3600]
        ]
        let url = try GuangYaPanClient.parseDownloadURLResponse(linkJSON)
        XCTAssertEqual(url.absoluteString, "https://cdn.guangyapan.com/download/abc?sig=123")
    }

    func testRemoteZipReaderSucceedsWhenHeadReturns403ForPresignedURL() async throws {
        // 构造真实 CBZ 字节流
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let zipURL = tmpDir.appendingPathComponent("sample.cbz")
        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        try ZipArchiveWriter.writeStoreArchive(entries: [ZipArchiveWriter.InputEntry(name: "001.jpg", data: fakeJpeg)], to: zipURL)
        let zipData = try Data(contentsOf: zipURL)

        PresignedNoHeadMockProtocol.payload = zipData
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PresignedNoHeadMockProtocol.self]
        let session = URLSession(configuration: config)
        let testURL = URL(string: "https://oss.guangyapan.mock/comic.cbz?signature=get-only")!

        // 1) 未传 knownFileSize：HEAD 会返回 403，必须通过 GET Range: bytes=0-0 成功探测
        let reader1 = try await RemoteZipArchiveReader.open(url: testURL, authHeader: nil, session: session)
        XCTAssertEqual(reader1.pageCount, 1)
        let img1 = try await reader1.readImageData(at: 0)
        XCTAssertEqual(img1, fakeJpeg)

        // 2) 传入 knownFileSize：直接跳过探测，0 次 HEAD 请求
        let reader2 = try await RemoteZipArchiveReader.open(
            url: testURL,
            authHeader: nil,
            knownFileSize: Int64(zipData.count),
            session: session
        )
        XCTAssertEqual(reader2.pageCount, 1)
    }
}

private final class PresignedNoHeadMockProtocol: URLProtocol {
    static var payload: Data = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if request.httpMethod == "HEAD" {
            let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let data = Self.payload
        if let rangeHeader = request.value(forHTTPHeaderField: "Range"),
           rangeHeader.hasPrefix("bytes=") {
            let spec = rangeHeader.dropFirst("bytes=".count)
            let parts = spec.split(separator: "-")
            let start = Int(parts[0]) ?? 0
            let end = parts.count > 1 ? min(Int(parts[1]) ?? (data.count - 1), data.count - 1) : (data.count - 1)
            let slice = data.subdata(in: start..<(end + 1))
            let headers = [
                "Content-Range": "bytes \(start)-\(end)/\(data.count)",
                "Content-Length": "\(slice.count)"
            ]
            let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: slice)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(data.count)"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

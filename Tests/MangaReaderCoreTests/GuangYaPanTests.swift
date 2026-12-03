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
}

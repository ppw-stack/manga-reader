import Foundation
import XCTest
@testable import MangaReaderCore

final class DiagnosticLogTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticLogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testRedactorMasksSensitiveCredentials() {
        let raw = "Authorization: Bearer super_secret_token_12345 url=https://alice:myPass99@nas.local/webdav?token=abc999 password=topsecret Cookie: sid=xyz"
        let redacted = LogRedactor.redact(raw)

        XCTAssertFalse(redacted.contains("super_secret_token_12345"))
        XCTAssertFalse(redacted.contains("myPass99"))
        XCTAssertFalse(redacted.contains("abc999"))
        XCTAssertFalse(redacted.contains("topsecret"))
        XCTAssertFalse(redacted.contains("sid=xyz"))
        XCTAssertTrue(redacted.contains("https://alice:***@nas.local/webdav"))
    }

    func testLoggerWritesRotatesAndFilters() {
        let logger = AppLogger(logsDirectory: tempDir, maxFileBytes: 220)
        logger.log(level: .info, category: .remote, message: "Connecting to https://user:secret@nas.local/share")
        logger.log(level: .warning, category: .archive, message: String(repeating: "A", count: 180))
        logger.log(level: .error, category: .reader, message: "Decode failed on page 3")
        logger.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.currentLogURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.previousLogURL.path))

        let all = logger.readRecentEntries(limit: 50, minimumLevel: .debug)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.first?.level, .error)
        XCTAssertEqual(all.first?.category, .reader)
        XCTAssertFalse(all.last?.message.contains("secret") ?? true)

        let errorsOnly = logger.readRecentEntries(limit: 50, minimumLevel: .error)
        XCTAssertEqual(errorsOnly.count, 1)
        XCTAssertEqual(errorsOnly.first?.category, .reader)
    }

    func testExportDiagnosticZipAndClear() throws {
        let logger = AppLogger(logsDirectory: tempDir)
        let service = DiagnosticLogService(logger: logger)
        logger.log(level: .info, category: .app, message: "Launch test entry")
        logger.flush()

        let zipURL = try service.exportDiagnosticZip(userNote: "SMB 卡住 password=hidden", includeOSLog: false)
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let zipData = try Data(contentsOf: zipURL)
        XCTAssertGreaterThan(zipData.count, 50)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4B, 0x03, 0x04])

        let zipString = String(data: zipData, encoding: .isoLatin1) ?? ""
        XCTAssertTrue(zipString.contains("device-info.txt"))
        XCTAssertTrue(zipString.contains("app-current.log"))
        XCTAssertTrue(zipString.contains("Launch test entry"))
        XCTAssertFalse(zipString.contains("hidden"))

        XCTAssertGreaterThan(service.totalLogSizeBytes(), 0)
        service.clearAllLogs()
        XCTAssertEqual(service.totalLogSizeBytes(), 0)
    }

    func testDiagnosticExportFilenamesAreUnique() throws {
        let logger = AppLogger(logsDirectory: tempDir)
        let service = DiagnosticLogService(logger: logger)
        logger.log(level: .info, category: .app, message: "Unique export test")
        logger.flush()

        let first = try service.exportDiagnosticZip(includeOSLog: false)
        let second = try service.exportDiagnosticZip(includeOSLog: false)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(first.lastPathComponent.hasPrefix("Taka-Logs-"))
    }

    func testUploadDiagnosticBundleSuccessAndAuthError() async throws {
        let logger = AppLogger(logsDirectory: tempDir)
        let service = DiagnosticLogService(logger: logger)
        logger.log(level: .error, category: .remote, message: "Upload test failure")
        logger.flush()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDiagnosticUploadURLProtocol.self]
        let session = URLSession(configuration: config)

        // 1. Success path
        MockDiagnosticUploadURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token-xyz")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/zip")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"id":"20261203-201500-abc123","filename":"20261203-201500-abc123.zip","size":512}"#
            return (response, Data(body.utf8))
        }

        let result = try await service.uploadDiagnosticBundle(
            endpointURLString: "https://logs.example.com/api/logs/upload",
            token: "test-token-xyz",
            userNote: "unit test",
            includeOSLog: false,
            session: session
        )
        XCTAssertEqual(result.id, "20261203-201500-abc123")
        XCTAssertEqual(result.size, 512)

        // 2. 401 unauthorized path
        MockDiagnosticUploadURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":"unauthorized"}"#.utf8))
        }

        do {
            _ = try await service.uploadDiagnosticBundle(
                endpointURLString: "https://logs.example.com/api/logs/upload",
                token: "wrong-token",
                includeOSLog: false,
                session: session
            )
            XCTFail("Expected serverRejected 401")
        } catch let err as DiagnosticLogError {
            XCTAssertEqual(err, .serverRejected(statusCode: 401, message: #"{"error":"unauthorized"}"#))
        }

        // 3. Missing token path
        do {
            _ = try await service.uploadDiagnosticBundle(
                endpointURLString: "https://logs.example.com/api/logs/upload",
                token: "",
                includeOSLog: false,
                session: session
            )
            XCTFail("Expected missingUploadToken")
        } catch let err as DiagnosticLogError {
            XCTAssertEqual(err, .missingUploadToken)
        }
    }
}

private final class MockDiagnosticUploadURLProtocol: URLProtocol {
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

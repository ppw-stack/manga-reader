import XCTest
import CoreGraphics
@testable import MangaReaderCore

final class Phase2ServicesTests: XCTestCase {

    // MARK: - 1. WebDAV PROPFIND 解析与 HTTP Range 请求

    func testWebDAVPropfindParsingAndRangeRequest() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/Comics/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/Comics/Vol10.cbz</D:href>
            <D:propstat><D:prop><D:displayname>Vol10.cbz</D:displayname><D:getcontentlength>158000000</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/Comics/Vol2.cbr</D:href>
            <D:propstat><D:prop><D:displayname>Vol2.cbr</D:displayname><D:getcontentlength>164000000</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/Comics/SciFi/</D:href>
            <D:propstat><D:prop><D:displayname>SciFi</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/Comics/.DS_Store</D:href>
            <D:propstat><D:prop><D:displayname>.DS_Store</D:displayname><D:getcontentlength>6148</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
          </D:response>
        </D:multistatus>
        """
        let items = try WebDAVClient.parsePropfindResponse(data: Data(xml.utf8), requestPath: "/Comics/")
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].name, "SciFi")
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[1].name, "Vol2.cbr")
        XCTAssertFalse(items[1].isStreamable)
        XCTAssertEqual(items[2].name, "Vol10.cbz")
        XCTAssertTrue(items[2].isStreamable)

        let client = WebDAVClient()
        let req = client.makeRangeRequest(
            url: URL(string: "https://dav.nas.local/Comics/Vol10.cbz")!,
            range: 0...65535,
            username: "reader",
            password: "secret"
        )
        XCTAssertEqual(req.value(forHTTPHeaderField: "Range"), "bytes=0-65535")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), WebDAVClient.makeBasicAuthHeader(username: "reader", password: "secret"))
    }

    // MARK: - 2. Komga OPDS / OPDS-PSE 解析

    func testOPDSPSEFeedParsing() throws {
        let atom = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:pse="http://vaemendis.net/ns/opds-pse/ns">
          <title>Komga 家庭书库</title>
          <entry>
            <id>book-004</id>
            <title>星穹回响 · 第 4 卷</title>
            <author><name>林野航</name></author>
            <summary>苍穹之翼篇</summary>
            <link rel="http://vaemendis.net/opds-pse/stream" type="image/jpeg" href="/opds/v1.2/books/book-004/pages/{pageNumber}?zero_based=true" pse:count="186"/>
          </entry>
        </feed>
        """
        let feed = try OPDSClient.parseFeed(data: Data(atom.utf8))
        XCTAssertEqual(feed.title, "Komga 家庭书库")
        XCTAssertEqual(feed.entries.count, 1)
        let entry = feed.entries[0]
        XCTAssertEqual(entry.author, "林野航")
        XCTAssertEqual(entry.pageCount, 186)
        XCTAssertTrue(entry.supportsPageStreaming)

        let resolved = entry.resolvePageStreamURL(pageIndex: 41, baseURL: URL(string: "https://komga.local:25600"))
        XCTAssertEqual(resolved?.absoluteString, "https://komga.local:25600/opds/v1.2/books/book-004/pages/41?zero_based=true")
    }

    // MARK: - 3. 自动去白边检测 (SPEC §5.2)

    func testBorderCropDetectorTrimsWhiteMargins() throws {
        // 生成 200×300 白底图片，中间 (40, 60, 120, 180) 为深色漫画画面
        let width = 200
        let height = 300
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 60, width: 120, height: 180))

        let image = try XCTUnwrap(ctx.makeImage())
        let cropped = BorderCropDetector.cropBorders(from: image, tolerance: 0.08)

        XCTAssertLessThan(cropped.width, 140)
        XCTAssertGreaterThan(cropped.width, 110)
        XCTAssertLessThan(cropped.height, 200)
        XCTAssertGreaterThan(cropped.height, 170)
    }

    // MARK: - 4. iPad 横屏双页排版 + 宽图自动独占 (SPEC §6)

    func testDoublePageSpreadPlannerWithCoverOffsetAndWideSpread() {
        // 无偏移，第 3 页是宽图跨页
        let spreadsNoOffset = DoublePageSpreadPlanner.buildSpreads(totalPages: 6, coverOffset: 0, widePageIndices: [3])
        XCTAssertEqual(spreadsNoOffset, [
            PageSpread(pages: [1, 2], isWideSolo: false),
            PageSpread(pages: [3], isWideSolo: true),
            PageSpread(pages: [4, 5], isWideSolo: false),
            PageSpread(pages: [6], isWideSolo: false)
        ])

        // 封面偏移 +1，第 1 页封面独立成页，后续 2-3、4-5 配对
        let spreadsWithCover = DoublePageSpreadPlanner.buildSpreads(totalPages: 5, coverOffset: 1, widePageIndices: [])
        XCTAssertEqual(spreadsWithCover, [
            PageSpread(pages: [1], isWideSolo: false),
            PageSpread(pages: [2, 3], isWideSolo: false),
            PageSpread(pages: [4, 5], isWideSolo: false)
        ])
    }

    // MARK: - 5. Wi-Fi 网页端传书 HTTP 服务实测 (GET / + POST /upload)

    func testWiFiTransferServerGetAndUpload() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storage = StorageManager(rootDirectory: tempRoot)
        let server = WiFiTransferServer(storage: storage)

        let readyExp = expectation(description: "server ready")
        let uploadExp = expectation(description: "file uploaded")
        let box = LockedTestBox()

        server.onFileUploaded = { url in
            box.setUploadedURL(url)
            uploadExp.fulfill()
        }

        try server.start(port: 0) { port in
            box.setBoundPort(port)
            readyExp.fulfill()
        }
        defer { server.stop() }

        await fulfillment(of: [readyExp], timeout: 5.0)
        let boundPort = box.boundPort
        XCTAssertGreaterThan(boundPort, 0)

        // 1. GET / 返回上传 HTML 页面
        let indexURL = URL(string: "http://127.0.0.1:\(boundPort)/")!
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: indexURL)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("MangaReader Wi-Fi 传书"))

        // 2. POST /upload?filename=sample.cbz 写入本地目录
        let payload = Data("PK\u{03}\u{04}mock-cbz-bytes".utf8)
        var postReq = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/upload?filename=sample.cbz")!)
        postReq.httpMethod = "POST"
        postReq.httpBody = payload
        let (postData, postResp) = try await URLSession.shared.data(for: postReq)
        XCTAssertEqual((postResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: postData, as: UTF8.self).contains(#""ok":true"#))

        await fulfillment(of: [uploadExp], timeout: 5.0)
        let saved = try XCTUnwrap(box.uploadedURL)
        XCTAssertEqual(saved.lastPathComponent, "sample.cbz")
        XCTAssertEqual(try Data(contentsOf: saved), payload)
    }

    func testStorageManagerResolvesThumbnailsAcrossSandboxUUIDRotation() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let storage = StorageManager(rootDirectory: tmpRoot)
        let realFile = storage.thumbnailsDirectory.appendingPathComponent("cover-uuid-123.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: realFile)

        // 1) 模拟 iOS 升级后旧沙盒 UUID 绝对路径失效，但文件已迁移至新容器 Thumbnails 目录
        let staleOldContainerPath = "/var/mobile/Containers/Data/Application/OLD-UUID-9999/Library/Application Support/MangaReader/Thumbnails/cover-uuid-123.jpg"
        let resolvedFromOld = storage.resolveThumbnailURL(for: staleOldContainerPath)
        XCTAssertEqual(resolvedFromOld?.path, realFile.path)

        // 2) 新版纯文件名格式直接解析
        let resolvedFromFilename = storage.resolveThumbnailURL(for: "cover-uuid-123.jpg")
        XCTAssertEqual(resolvedFromFilename?.path, realFile.path)

        // 3) 不存在的封面返回 nil
        XCTAssertNil(storage.resolveThumbnailURL(for: "missing-cover.jpg"))
    }
}

private final class LockedTestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _boundPort: UInt16 = 0
    private var _uploadedURL: URL?

    var boundPort: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return _boundPort
    }

    var uploadedURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return _uploadedURL
    }

    func setBoundPort(_ port: UInt16) {
        lock.lock(); defer { lock.unlock() }
        _boundPort = port
    }

    func setUploadedURL(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        _uploadedURL = url
    }
}

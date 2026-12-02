import XCTest
import Network
@testable import MangaReaderCore

final class Sprint2RemoteTests: XCTestCase {

    /// 启动一个支持 HEAD / GET / HTTP Range (206 Partial Content) 的极简本地测试服务器
    private final class MockRangeHTTPServer: @unchecked Sendable {
        private let fileData: Data
        private let queue = DispatchQueue(label: "com.mangareader.test.rangeserver")
        private var listener: NWListener?

        init(fileData: Data) {
            self.fileData = fileData
        }

        func start() async throws -> UInt16 {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            self.listener = listener

            return await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { state in
                    if case .ready = state, let port = listener.port?.rawValue {
                        continuation.resume(returning: port)
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    self?.handle(conn)
                }
                listener.start(queue: queue)
            }
        }

        func stop() {
            listener?.cancel()
            listener = nil
        }

        private func handle(_ conn: NWConnection) {
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
                guard let self, let data else {
                    conn.cancel()
                    return
                }
                let text = String(decoding: data, as: UTF8.self)
                let lines = text.components(separatedBy: "\r\n")
                let method = lines.first?.split(separator: " ").first.map(String.init) ?? "GET"

                if method == "HEAD" {
                    let header = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Length: \(self.fileData.count)\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    return
                }

                if let rangeLine = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                    let spec = rangeLine.dropFirst("range: bytes=".count).trimmingCharacters(in: .whitespaces)
                    let parts = spec.split(separator: "-")
                    let start = Int(parts[0]) ?? 0
                    let end = (parts.count > 1 ? Int(parts[1]) : nil) ?? (self.fileData.count - 1)
                    let clampedEnd = min(end, self.fileData.count - 1)
                    let slice = self.fileData.subdata(in: start..<(clampedEnd + 1))
                    let header = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(start)-\(clampedEnd)/\(self.fileData.count)\r\nContent-Length: \(slice.count)\r\nConnection: close\r\n\r\n"
                    var resp = Data(header.utf8)
                    resp.append(slice)
                    conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
                    return
                }

                let header = "HTTP/1.1 200 OK\r\nContent-Length: \(self.fileData.count)\r\nConnection: close\r\n\r\n"
                var resp = Data(header.utf8)
                resp.append(self.fileData)
                conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    func testRemoteZipArchiveStreamingAndDownloadAndConnectivity() async throws {
        // 使用项目中真实的 6 页原创演示 CBZ
        let demoPath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MangaReaderCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("MangaReader/Resources/SampleCovers/echoes_vol4_demo.cbz")

        let cbzData = try Data(contentsOf: demoPath)
        let server = MockRangeHTTPServer(fileData: cbzData)
        let port = try await server.start()
        defer { server.stop() }

        let remoteURL = URL(string: "http://127.0.0.1:\(port)/echoes_vol4_demo.cbz")!

        // 1. 连通性测速
        let ping = await RemoteConnectivityTester.test(protocolType: .opds, hostURLString: remoteURL.absoluteString)
        XCTAssertTrue(ping.isOnline)
        XCTAssertNotNil(ping.latencyMs)

        // 2. HTTP Range 远端 CBZ 流式直读（不下载整包，直接解析 6 页 + ComicInfo.xml + 抽取第 3 页）
        let remoteReader = try await RemoteZipArchiveReader.open(url: remoteURL)
        XCTAssertEqual(remoteReader.pageCount, 6)

        let rawXML = try await remoteReader.readComicInfoData()
        let xmlData = try XCTUnwrap(rawXML)
        let meta = try XCTUnwrap(ComicInfoParser.parse(data: xmlData))
        XCTAssertTrue(meta.isAutoDetectedRTL)
        XCTAssertEqual(meta.writer, "林野航")

        let page3Data = try await remoteReader.readImageData(at: 2)
        let dims = try XCTUnwrap(ImageIODecoder.readPixelDimensions(from: page3Data))
        XCTAssertGreaterThan(dims.width, 400)
        XCTAssertGreaterThan(dims.height, 400)

        // 3. 真实流式下载队列写入本地目录
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let storage = StorageManager(rootDirectory: tempRoot)
        let downloader = DownloadManager(storage: storage)

        let downloadedURL = try await downloader.download(from: remoteURL, suggestedFilename: "echoes_vol4_demo.cbz")
        XCTAssertEqual(try Data(contentsOf: downloadedURL).count, cbzData.count)
    }

    func testSMBAddressParser() throws {
        let hostOnly = try SMBAddressParser.parse("smb://192.168.1.10")
        XCTAssertEqual(hostOnly.serverURL.absoluteString, "smb://192.168.1.10")
        XCTAssertNil(hostOnly.shareName)
        XCTAssertEqual(hostOnly.subpath, "")

        let withShare = try SMBAddressParser.parse("192.168.1.10/Comics")
        XCTAssertEqual(withShare.serverURL.absoluteString, "smb://192.168.1.10")
        XCTAssertEqual(withShare.shareName, "Comics")
        XCTAssertEqual(withShare.subpath, "")

        let nested = try SMBAddressParser.parse("smb://192.168.1.10/Comics/SciFi/Vol01.cbz")
        XCTAssertEqual(nested.shareName, "Comics")
        XCTAssertEqual(nested.subpath, "SciFi/Vol01.cbz")
    }
}

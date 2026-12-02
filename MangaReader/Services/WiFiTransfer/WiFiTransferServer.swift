import Foundation
import Network
import Darwin

/// 局域网 Wi-Fi 网页端传书 HTTP 服务（基于 Apple Network.framework，零第三方依赖，SPEC §2.2 & §5.2）
public final class WiFiTransferServer: @unchecked Sendable {
    public let storage: StorageManager
    public var onFileUploaded: (@Sendable (URL) -> Void)?

    private let queue = DispatchQueue(label: "com.mangareader.wifitransfer", qos: .userInitiated)
    private var listener: NWListener?
    private(set) public var boundPort: UInt16 = 0
    private(set) public var isRunning: Bool = false

    public init(storage: StorageManager = .shared) {
        self.storage = storage
    }

    public var serverURLString: String {
        let ip = Self.localIPv4Address() ?? "127.0.0.1"
        let port = boundPort == 0 ? 8888 : boundPort
        return "http://\(ip):\(port)"
    }

    public func start(port: UInt16 = 8888, onReady: (@Sendable (UInt16) -> Void)? = nil) throws {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? 8888)
        let newListener = try NWListener(using: params, on: nwPort)

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let actualPort = newListener.port?.rawValue ?? port
                self.boundPort = actualPort
                self.isRunning = true
                onReady?(actualPort)
            case .failed, .cancelled:
                self.isRunning = false
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        self.listener = newListener
        newListener.start(queue: queue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        boundPort = 0
    }

    // MARK: - Connection & HTTP Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data(), expectedBodyLength: nil, headerEndIndex: nil)
    }

    private func receiveHTTPRequest(
        on connection: NWConnection,
        buffer: Data,
        expectedBodyLength: Int?,
        headerEndIndex: Int?
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let content { accumulated.append(content) }

            var resolvedHeaderEnd = headerEndIndex
            var resolvedBodyLen = expectedBodyLength

            if resolvedHeaderEnd == nil, let range = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                resolvedHeaderEnd = range.upperBound
                let headerData = accumulated.subdata(in: 0..<range.lowerBound)
                let headerText = String(data: headerData, encoding: .utf8) ?? ""
                resolvedBodyLen = Self.parseContentLength(from: headerText)
            }

            if let hEnd = resolvedHeaderEnd {
                let bodyLen = resolvedBodyLen ?? 0
                let currentBodyLen = accumulated.count - hEnd
                if currentBodyLen >= bodyLen || isComplete || error != nil {
                    self.processCompleteRequest(accumulated, headerEnd: hEnd, bodyLength: bodyLen, on: connection)
                    return
                }
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            self.receiveHTTPRequest(
                on: connection,
                buffer: accumulated,
                expectedBodyLength: resolvedBodyLen,
                headerEndIndex: resolvedHeaderEnd
            )
        }
    }

    private func processCompleteRequest(_ data: Data, headerEnd: Int, bodyLength: Int, on connection: NWConnection) {
        let headerData = data.subdata(in: 0..<max(0, headerEnd - 4))
        let headerText = String(data: headerData, encoding: .utf8) ?? ""
        let requestLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ").map(String.init)
        guard parts.count >= 2 else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8), on: connection)
            return
        }

        let method = parts[0].uppercased()
        let rawTarget = parts[1]

        if method == "GET" && (rawTarget == "/" || rawTarget.hasPrefix("/?")) {
            let html = Self.uploadPageHTML()
            sendResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8), on: connection)
            return
        }

        if method == "POST" && rawTarget.hasPrefix("/upload") {
            let filename = Self.extractFilename(fromTarget: rawTarget) ?? "upload_\(Int(Date().timeIntervalSince1970)).cbz"
            let safeName = (filename as NSString).lastPathComponent
            let bodyEnd = min(data.count, headerEnd + bodyLength)
            let bodyData = data.subdata(in: headerEnd..<bodyEnd)

            storage.ensureDirectoriesExist()
            let destURL = storage.localComicsDirectory.appendingPathComponent(safeName)
            do {
                try bodyData.write(to: destURL, options: .atomic)
                onFileUploaded?(destURL)
                let json = #"{"ok":true,"filename":"\#(safeName)","bytes":\#(bodyData.count)}"#
                sendResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(json.utf8), on: connection)
            } catch {
                let errJSON = #"{"ok":false,"error":"\#(error.localizedDescription)"}"#
                sendResponse(status: "500 Internal Server Error", contentType: "application/json; charset=utf-8", body: Data(errJSON.utf8), on: connection)
            }
            return
        }

        sendResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8), on: connection)
    }

    private func sendResponse(status: String, contentType: String, body: Data, on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parseContentLength(from headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(value) ?? 0
            }
        }
        return 0
    }

    private static func extractFilename(fromTarget target: String) -> String? {
        guard let comps = URLComponents(string: "http://localhost\(target)"),
              let item = comps.queryItems?.first(where: { $0.name == "filename" }),
              let value = item.value, !value.isEmpty else {
            return nil
        }
        return value
    }

    public static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: current.pointee.ifa_name)
                    if name == "en0" { return ip }
                    if fallback == nil { fallback = ip }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallback
    }

    private static func uploadPageHTML() -> String {
        """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>MangaReader Wi-Fi 传书</title>
        <style>body{font-family:-apple-system,sans-serif;background:#F2F2F7;color:#111827;margin:0;padding:32px 16px;display:flex;justify-content:center}
        .card{background:#fff;border:1px solid #E5E7EB;border-radius:16px;padding:24px;max-width:460px;width:100%}
        h1{font-size:20px;margin:0 0 8px}p{color:#6B7280;font-size:14px;margin:0 0 20px}
        button{background:#007AFF;color:#fff;border:0;border-radius:999px;padding:12px 20px;font-size:15px;font-weight:600;cursor:pointer;width:100%;margin-top:12px}
        #status{margin-top:14px;font-size:13px;color:#34C759}</style></head>
        <body><div class="card"><h1>MangaReader Wi-Fi 传书</h1>
        <p>选择 CBZ / CBR / ZIP / PDF 漫画文件直接传入设备书架。</p>
        <input id="file" type="file" accept=".cbz,.cbr,.zip,.pdf" />
        <button onclick="upload()">上传到设备</button><div id="status"></div></div>
        <script>async function upload(){const f=document.getElementById('file').files[0];if(!f)return;
        const r=await fetch('/upload?filename='+encodeURIComponent(f.name),{method:'POST',body:f});
        const j=await r.json();document.getElementById('status').innerText=j.ok?('已上传：'+j.filename):('失败：'+j.error);}</script>
        </body></html>
        """
    }
}

import Foundation
import Network
import Darwin

/// 局域网 Wi-Fi 网页端传书 HTTP 服务（基于 Apple Network.framework，零第三方依赖，Sprint 3 升级为流式边收边写磁盘防 OOM）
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

    // MARK: - Streaming Connection State

    private final class UploadSessionState: @unchecked Sendable {
        var headerBuffer = Data()
        var headersParsed = false
        var method = ""
        var rawTarget = ""
        var expectedBodyLength: Int64 = 0
        var writtenBodyBytes: Int64 = 0
        var fileHandle: FileHandle?
        var destinationURL: URL?
        var safeFileName: String = ""
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let state = UploadSessionState()
        receiveNextChunk(on: connection, state: state)
    }

    private func receiveNextChunk(on connection: NWConnection, state: UploadSessionState) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else {
                try? state.fileHandle?.close()
                connection.cancel()
                return
            }

            if let content, !content.isEmpty {
                if !state.headersParsed {
                    state.headerBuffer.append(content)
                    if let range = state.headerBuffer.range(of: Data("\r\n\r\n".utf8)) {
                        let headerData = state.headerBuffer.subdata(in: 0..<range.lowerBound)
                        let initialBody = state.headerBuffer.subdata(in: range.upperBound..<state.headerBuffer.count)
                        state.headerBuffer.removeAll(keepingCapacity: false)
                        state.headersParsed = true

                        if !self.beginRequest(headerData: headerData, initialBody: initialBody, state: state, on: connection) {
                            return
                        }
                    }
                } else {
                    self.appendBodyChunk(content, state: state, on: connection)
                }
            }

            if state.headersParsed && state.method == "POST" && state.writtenBodyBytes >= state.expectedBodyLength {
                self.finishUpload(state: state, on: connection)
                return
            }

            if isComplete || error != nil {
                if state.headersParsed && state.method == "POST" && state.fileHandle != nil {
                    self.finishUpload(state: state, on: connection)
                } else {
                    try? state.fileHandle?.close()
                    connection.cancel()
                }
                return
            }

            self.receiveNextChunk(on: connection, state: state)
        }
    }

    /// 返回 true 表示需要继续读取 body；返回 false 表示请求已处理完并关闭连接
    private func beginRequest(
        headerData: Data,
        initialBody: Data,
        state: UploadSessionState,
        on connection: NWConnection
    ) -> Bool {
        let headerText = String(data: headerData, encoding: .utf8) ?? ""
        let requestLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ").map(String.init)
        guard parts.count >= 2 else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8), on: connection)
            return false
        }

        state.method = parts[0].uppercased()
        state.rawTarget = parts[1]
        state.expectedBodyLength = Self.parseContentLength(from: headerText)

        if state.method == "GET" && (state.rawTarget == "/" || state.rawTarget.hasPrefix("/?")) {
            let html = Self.uploadPageHTML()
            sendResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8), on: connection)
            return false
        }

        if state.method == "POST" && state.rawTarget.hasPrefix("/upload") {
            let rawName = Self.extractFilename(fromTarget: state.rawTarget) ?? "upload_\(Int(Date().timeIntervalSince1970)).cbz"
            let safeName = (rawName as NSString).lastPathComponent
            storage.ensureDirectoriesExist()
            let destURL = storage.localComicsDirectory.appendingPathComponent(safeName)
            let fm = FileManager.default
            if fm.fileExists(atPath: destURL.path) {
                try? fm.removeItem(at: destURL)
            }
            fm.createFile(atPath: destURL.path, contents: nil)
            do {
                state.fileHandle = try FileHandle(forWritingTo: destURL)
                state.destinationURL = destURL
                state.safeFileName = safeName
                if !initialBody.isEmpty {
                    appendBodyChunk(initialBody, state: state, on: connection)
                }
                return true
            } catch {
                AppLogger.error(.wifi, "WiFi transfer upload write failed file=\(safeName)", error: error)
                let errJSON = #"{"ok":false,"error":"\#(error.localizedDescription)"}"#
                sendResponse(status: "500 Internal Server Error", contentType: "application/json; charset=utf-8", body: Data(errJSON.utf8), on: connection)
                return false
            }
        }

        sendResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8), on: connection)
        return false
    }

    private func appendBodyChunk(_ chunk: Data, state: UploadSessionState, on connection: NWConnection) {
        guard let handle = state.fileHandle else { return }
        let remaining = max(0, state.expectedBodyLength - state.writtenBodyBytes)
        let bytesToWrite: Data
        if state.expectedBodyLength > 0 && Int64(chunk.count) > remaining {
            bytesToWrite = chunk.prefix(Int(remaining))
        } else {
            bytesToWrite = chunk
        }
        if !bytesToWrite.isEmpty {
            try? handle.write(contentsOf: bytesToWrite)
            state.writtenBodyBytes += Int64(bytesToWrite.count)
        }
    }

    private func finishUpload(state: UploadSessionState, on connection: NWConnection) {
        try? state.fileHandle?.close()
        state.fileHandle = nil
        if let destURL = state.destinationURL {
            onFileUploaded?(destURL)
        }
        let json = #"{"ok":true,"filename":"\#(state.safeFileName)","bytes":\#(state.writtenBodyBytes)}"#
        sendResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(json.utf8), on: connection)
    }

    private func sendResponse(status: String, contentType: String, body: Data, on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parseContentLength(from headerText: String) -> Int64 {
        for line in headerText.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int64(value) ?? 0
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
        .card{background:#fff;border:1px solid #E5E7EB;border-radius:16px;padding:24px;max-width:520px;width:100%}
        h1{font-size:20px;margin:0 0 8px}p{color:#6B7280;font-size:14px;margin:0 0 18px}
        .drop{border:2px dashed #007AFF;border-radius:14px;padding:28px 16px;text-align:center;background:#F8FAFC;cursor:pointer}
        .drop.over{background:#EFF6FF}
        button{background:#007AFF;color:#fff;border:0;border-radius:999px;padding:12px 20px;font-size:15px;font-weight:600;cursor:pointer;width:100%;margin-top:14px}
        .bar{height:6px;background:#E5E7EB;border-radius:999px;overflow:hidden;margin-top:12px}
        .fill{height:100%;width:0%;background:#007AFF;transition:width .1s}
        #log{margin-top:14px;font-size:13px;line-height:1.6;color:#374151}</style></head>
        <body><div class="card"><h1>MangaReader Wi-Fi 传书</h1>
        <p>拖拽或选择多个 CBZ / CBR / ZIP / PDF 文件，流式高速写入设备书架（支持大体积单行本）。</p>
        <div class="drop" id="drop" onclick="document.getElementById('file').click()">点击选择或拖拽漫画文件到此处</div>
        <input id="file" type="file" multiple accept=".cbz,.cbr,.zip,.rar,.pdf" style="display:none" onchange="uploadFiles(this.files)" />
        <div class="bar"><div class="fill" id="fill"></div></div>
        <div id="log"></div></div>
        <script>
        const drop=document.getElementById('drop'),fill=document.getElementById('fill'),log=document.getElementById('log');
        drop.ondragover=e=>{e.preventDefault();drop.classList.add('over')};
        drop.ondragleave=()=>drop.classList.remove('over');
        drop.ondrop=e=>{e.preventDefault();drop.classList.remove('over');uploadFiles(e.dataTransfer.files)};
        async function uploadFiles(files){
          for(const f of files){
            await new Promise((resolve)=>{
              const xhr=new XMLHttpRequest();
              xhr.open('POST','/upload?filename='+encodeURIComponent(f.name));
              xhr.upload.onprogress=e=>{if(e.lengthComputable){fill.style.width=Math.round(e.loaded/e.total*100)+'%'}};
              xhr.onload=()=>{const j=JSON.parse(xhr.responseText||'{}');log.innerHTML+=(j.ok?'✅ 已导入：':'❌ 失败：')+f.name+'<br>';resolve()};
              xhr.onerror=()=>{log.innerHTML+='❌ 网络错误：'+f.name+'<br>';resolve()};
              xhr.send(f);
            });
          }
          fill.style.width='100%';
        }
        </script></body></html>
        """
    }
}

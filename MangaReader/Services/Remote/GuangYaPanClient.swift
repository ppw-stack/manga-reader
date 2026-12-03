import Foundation

public struct ParsedGuangYaURL: Sendable, Equatable {
    public let sourceID: UUID
    public let fileID: String
    public let fileName: String
}

public enum GuangYaPanURLCodec {
    public static func makeURL(sourceID: UUID, fileID: String, fileName: String = "") -> String {
        let safeID = fileID.isEmpty ? "root" : fileID
        var base = "guangyapan://\(sourceID.uuidString)/\(safeID)"
        if !fileName.isEmpty {
            let encoded = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileName
            base += "/\(encoded)"
        }
        return base
    }

    public static func parse(_ raw: String) -> ParsedGuangYaURL? {
        guard raw.lowercased().hasPrefix("guangyapan://"),
              let url = URL(string: raw),
              let host = url.host,
              let sourceID = UUID(uuidString: host) else {
            return nil
        }
        let parts = url.path
            .split(separator: "/")
            .map { String($0).removingPercentEncoding ?? String($0) }
            .filter { !$0.isEmpty }
        let rawFileID = parts.first ?? "root"
        let fileID = (rawFileID == "root" || rawFileID == "0") ? "" : rawFileID
        let fileName = parts.count > 1 ? parts.dropFirst().joined(separator: "/") : ""
        return ParsedGuangYaURL(sourceID: sourceID, fileID: fileID, fileName: fileName)
    }
}

public enum GuangYaPanClientError: Error, LocalizedError {
    case missingCredential
    case invalidResponse(String)
    case apiError(code: Int, message: String)
    case missingSignedURL

    public var errorDescription: String? {
        switch self {
        case .missingCredential: return "光鸭网盘未登录或凭证已失效，请重新扫码或短信登录"
        case .invalidResponse(let msg): return "光鸭接口响应异常：\(msg)"
        case .apiError(let code, let msg): return "光鸭接口报错 (\(code))：\(msg)"
        case .missingSignedURL: return "未能获取光鸭文件下载直链"
        }
    }
}

/// 生产实测限频保护（对齐 medialab：列目录 ≤ 5 次/秒，换直链 ≤ 2 次/秒）
private actor GuangYaRateLimiter {
    static let shared = GuangYaRateLimiter()

    private var lastListTime: Date = .distantPast
    private var lastLinkTime: Date = .distantPast

    func acquireListSlot() async {
        let minInterval: TimeInterval = 0.21
        let elapsed = Date().timeIntervalSince(lastListTime)
        if elapsed < minInterval {
            try? await Task.sleep(for: .seconds(minInterval - elapsed))
        }
        lastListTime = Date()
    }

    func acquireLinkSlot() async {
        let minInterval: TimeInterval = 0.52
        let elapsed = Date().timeIntervalSince(lastLinkTime)
        if elapsed < minInterval {
            try? await Task.sleep(for: .seconds(minInterval - elapsed))
        }
        lastLinkTime = Date()
    }
}

/// 光鸭网盘原生业务客户端（列目录、换取签名直链、自动 Token 续期与 Keychain 回写）
public final class GuangYaPanClient: Sendable {
    public static let shared = GuangYaPanClient()
    public static let apiBaseURL = "https://api.guangyapan.com"
    public static let listPath = "/userres/v1/file/get_file_list"
    public static let downloadLinkPath = "/userres/v1/get_res_download_url"

    private let session: URLSession
    private let keychain: KeychainService
    private let authService: GuangYaPanAuthService

    public init(
        session: URLSession = .shared,
        keychain: KeychainService = .shared,
        authService: GuangYaPanAuthService = .shared
    ) {
        self.session = session
        self.keychain = keychain
        self.authService = authService
    }

    // MARK: - Keychain Credential Helpers

    public func saveCredential(_ cred: GuangYaPanCredential, forSourceID sourceID: UUID) throws {
        let json = try cred.toJSONString()
        try keychain.saveSecret(json, forAccount: sourceID.uuidString)
    }

    public func loadCredential(forSourceID sourceID: UUID) -> GuangYaPanCredential? {
        guard let raw = keychain.loadSecret(forAccount: sourceID.uuidString) else { return nil }
        return try? GuangYaPanCredential.fromJSONString(raw)
    }

    // MARK: - Directory Listing

    public func listDirectory(sourceID: UUID, folderID: String = "") async throws -> [RemoteDirectoryItem] {
        var cred = try await ensureValidCredential(forSourceID: sourceID)
        var allItems: [RemoteDirectoryItem] = []
        var page = 0
        let pageSize = 100

        while page < 50 {
            await GuangYaRateLimiter.shared.acquireListSlot()
            let body: [String: Any] = [
                "parentId": folderID,
                "page": page,
                "pageSize": pageSize,
                "orderBy": 0,
                "sortType": 0,
                "fileTypes": []
            ]

            let (json, updatedCred) = try await postAPIWithAutoRetry(
                path: Self.listPath,
                payload: body,
                credential: cred,
                sourceID: sourceID
            )
            cred = updatedCred

            let (pageItems, total) = try Self.parseFileListResponse(json, sourceID: sourceID)
            allItems.append(contentsOf: pageItems)

            if pageItems.count < pageSize || (total > 0 && allItems.count >= total) {
                break
            }
            page += 1
        }

        return allItems.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func parseFileListResponse(
        _ json: [String: Any],
        sourceID: UUID
    ) throws -> (items: [RemoteDirectoryItem], total: Int) {
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
            let msg = (json["msg"] as? String) ?? (json["message"] as? String) ?? "未知错误"
            throw GuangYaPanClientError.apiError(code: code, message: msg)
        }
        let dataObj = (json["data"] as? [String: Any]) ?? json
        let list = (dataObj["list"] as? [[String: Any]]) ?? []
        let total = (dataObj["total"] as? NSNumber)?.intValue ?? list.count

        var results: [RemoteDirectoryItem] = []
        for item in list {
            let fileID = (item["fileId"] as? String) ?? (item["fileId"] as? NSNumber)?.stringValue ?? ""
            let name = (item["fileName"] as? String) ?? ""
            guard !fileID.isEmpty, !name.isEmpty, !ArchiveEntryFilter.isJunkPath(name) else { continue }
            let resType = (item["resType"] as? NSNumber)?.intValue ?? 1
            let isDir = (resType == 2)
            let size = (item["fileSize"] as? NSNumber)?.int64Value ?? 0
            let href = GuangYaPanURLCodec.makeURL(sourceID: sourceID, fileID: fileID, fileName: name)
            results.append(
                RemoteDirectoryItem(
                    href: href,
                    name: name,
                    isDirectory: isDir,
                    contentLength: size
                )
            )
        }
        return (results, total)
    }

    // MARK: - Signed Direct Download URL

    public func fetchDownloadURL(sourceID: UUID, fileID: String) async throws -> URL {
        let cred = try await ensureValidCredential(forSourceID: sourceID)
        await GuangYaRateLimiter.shared.acquireLinkSlot()
        let (json, _) = try await postAPIWithAutoRetry(
            path: Self.downloadLinkPath,
            payload: ["fileId": fileID],
            credential: cred,
            sourceID: sourceID
        )
        return try Self.parseDownloadURLResponse(json)
    }

    public static func parseDownloadURLResponse(_ json: [String: Any]) throws -> URL {
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
            let msg = (json["msg"] as? String) ?? (json["message"] as? String) ?? "未知错误"
            throw GuangYaPanClientError.apiError(code: code, message: msg)
        }
        let dataObj = (json["data"] as? [String: Any]) ?? json
        let rawURL = (dataObj["signedURL"] as? String)
            ?? (dataObj["downloadUrl"] as? String)
            ?? (dataObj["url"] as? String)
            ?? ""
        guard let url = URL(string: rawURL), !rawURL.isEmpty else {
            throw GuangYaPanClientError.missingSignedURL
        }
        return url
    }

    // MARK: - Connectivity Test

    public func testConnection(credential: GuangYaPanCredential) async -> ConnectivityResult {
        let start = Date()
        do {
            let body: [String: Any] = [
                "parentId": "",
                "page": 0,
                "pageSize": 1,
                "orderBy": 0,
                "sortType": 0,
                "fileTypes": []
            ]
            let (json, statusCode) = try await rawPostAPI(path: Self.listPath, payload: body, credential: credential)
            let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
            if statusCode == 401 || statusCode == 403 {
                return .authRequired(latencyMs: ms)
            }
            if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
                if code == 117 || code == 401 {
                    return .authRequired(latencyMs: ms)
                }
                let msg = (json["msg"] as? String) ?? "code=\(code)"
                return .offline(reason: msg)
            }
            return .online(latencyMs: ms)
        } catch {
            return .offline(reason: error.localizedDescription)
        }
    }

    // MARK: - Auto Refresh & HTTP Execution

    private func ensureValidCredential(forSourceID sourceID: UUID) async throws -> GuangYaPanCredential {
        guard var cred = loadCredential(forSourceID: sourceID), !cred.accessToken.isEmpty else {
            throw GuangYaPanClientError.missingCredential
        }
        if cred.needsRefresh(), !cred.refreshToken.isEmpty {
            if let refreshed = try? await authService.refreshToken(credential: cred) {
                cred = refreshed
                try? saveCredential(refreshed, forSourceID: sourceID)
            }
        }
        return cred
    }

    private func postAPIWithAutoRetry(
        path: String,
        payload: [String: Any],
        credential: GuangYaPanCredential,
        sourceID: UUID
    ) async throws -> ([String: Any], GuangYaPanCredential) {
        let (json, statusCode) = try await rawPostAPI(path: path, payload: payload, credential: credential)
        let bizCode = (json["code"] as? NSNumber)?.intValue

        // 遇 401 或业务码 117（Token 失效）时自动强制刷新一次并重试
        if (statusCode == 401 || bizCode == 117), !credential.refreshToken.isEmpty {
            let refreshed = try await authService.refreshToken(credential: credential)
            try? saveCredential(refreshed, forSourceID: sourceID)
            let (retryJSON, _) = try await rawPostAPI(path: path, payload: payload, credential: refreshed)
            return (retryJSON, refreshed)
        }

        return (json, credential)
    }

    private func rawPostAPI(
        path: String,
        payload: [String: Any],
        credential: GuangYaPanCredential
    ) async throws -> ([String: Any], Int) {
        guard let url = URL(string: "\(Self.apiBaseURL)\(path)") else {
            throw GuangYaPanClientError.invalidResponse("无效接口地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(credential.clientID.isEmpty ? GuangYaPanAuthService.clientIDMac : credential.clientID, forHTTPHeaderField: "X-Client-Id")
        request.setValue(credential.deviceID, forHTTPHeaderField: "X-Device-Id")
        request.setValue(credential.deviceID, forHTTPHeaderField: "did")
        request.setValue(credential.isClientMode ? "6" : "4", forHTTPHeaderField: "dt")
        request.setValue("1.1.2", forHTTPHeaderField: "av")
        request.setValue("1010", forHTTPHeaderField: "vc")
        request.setValue("https://www.guangyapan.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.guangyapan.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue(Self.generateTraceparent(), forHTTPHeaderField: "traceparent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(decoding: data.prefix(160), as: UTF8.self)
            throw GuangYaPanClientError.invalidResponse("HTTP \(statusCode) 非 JSON 响应: \(preview)")
        }
        return (obj, statusCode)
    }

    private static func generateTraceparent() -> String {
        let traceID = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let spanID = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        return "00-\(traceID)-\(spanID)-01"
    }
}

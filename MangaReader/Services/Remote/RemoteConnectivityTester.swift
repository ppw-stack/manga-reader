import Foundation
import Network

public enum ConnectivityResult: Sendable, Equatable {
    case online(latencyMs: Int)
    case authRequired(latencyMs: Int)
    case offline(reason: String)

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    public var latencyMs: Int? {
        switch self {
        case .online(let ms), .authRequired(let ms): return ms
        case .offline: return nil
        }
    }

    public var statusDescription: String {
        switch self {
        case .online(let ms): return "连接成功 · 延迟 \(ms)ms"
        case .authRequired(let ms): return "服务器在线 (\(ms)ms)，但认证失败 (401/403)"
        case .offline(let reason): return "连接失败：\(reason)"
        }
    }
}

/// 远程源真实连通性与延迟测速器（WebDAV PROPFIND / OPDS GET / SMB TCP 445，Sprint 2）
public enum RemoteConnectivityTester {
    public static func test(
        protocolType: SourceProtocol,
        hostURLString: String,
        username: String? = nil,
        password: String? = nil,
        timeout: TimeInterval = 6.0
    ) async -> ConnectivityResult {
        let trimmed = hostURLString.trimmingCharacters(in: .whitespacesAndNewlines)

        switch protocolType {
        case .smb:
            return await SMBClient().testConnection(
                urlString: trimmed,
                username: username,
                password: password
            )

        case .icloud:
            return .online(latencyMs: 1)

        case .guangyapan:
            if let raw = password, let cred = try? GuangYaPanCredential.fromJSONString(raw) {
                return await GuangYaPanClient.shared.testConnection(credential: cred)
            }
            return .authRequired(latencyMs: 1)

        case .kavita:
            if let raw = password, let cred = try? KavitaCredential.fromJSONString(raw) {
                return await KavitaClient.shared.testConnection(credential: cred)
            }
            return .authRequired(latencyMs: 1)

        case .local:
            return .online(latencyMs: 15)

        case .webdav, .opds:
            guard let url = URL(string: trimmed),
                  let host = url.host, !host.isEmpty else {
                return .offline(reason: "服务器地址格式无效")
            }

            let start = Date()
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = (protocolType == .webdav) ? "PROPFIND" : "GET"
            if protocolType == .webdav {
                request.setValue("0", forHTTPHeaderField: "Depth")
            }
            if let username, !username.isEmpty, let password {
                request.setValue(
                    WebDAVClient.makeBasicAuthHeader(username: username, password: password),
                    forHTTPHeaderField: "Authorization"
                )
            }
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                if let http = response as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        return .online(latencyMs: ms)
                    } else if http.statusCode == 401 || http.statusCode == 403 {
                        AppLogger.warning(.remote, "Connectivity auth required protocol=\(protocolType.rawValue) host=\(host) status=\(http.statusCode)")
                        return .authRequired(latencyMs: ms)
                    } else {
                        AppLogger.warning(.remote, "Connectivity HTTP error protocol=\(protocolType.rawValue) host=\(host) status=\(http.statusCode)")
                        return .offline(reason: "HTTP \(http.statusCode)")
                    }
                }
                return .online(latencyMs: ms)
            } catch {
                AppLogger.error(.remote, "Connectivity failed protocol=\(protocolType.rawValue) host=\(host)", error: error)
                return .offline(reason: error.localizedDescription)
            }
        }
    }

    private static func testTCPHandshake(host: String, port: UInt16, timeout: TimeInterval) async -> ConnectivityResult {
        let start = Date()
        return await withCheckedContinuation { continuation in
            let endpointPort = NWEndpoint.Port(rawValue: port) ?? 445
            let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
            let queue = DispatchQueue(label: "com.mangareader.smbping")
            let finished = LockedFlag()

            @Sendable func complete(_ result: ConnectivityResult) {
                guard finished.markOnce() else { return }
                connection.cancel()
                continuation.resume(returning: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                    complete(.online(latencyMs: ms))
                case .failed(let err):
                    complete(.offline(reason: err.localizedDescription))
                default:
                    break
                }
            }

            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                complete(.offline(reason: "连接超时 (\(Int(timeout))s)"))
            }
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func markOnce() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

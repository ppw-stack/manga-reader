import Foundation
import Observation

public enum DownloadError: Error, LocalizedError {
    case httpError(Int)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .httpError(let code): return "下载失败 (HTTP \(code))"
        case .cancelled: return "下载已取消"
        }
    }
}

/// 真实流式离线下载管理器（边收边写磁盘，避免大体积漫画触发内存峰值，Sprint 2）
@Observable
public final class DownloadManager: @unchecked Sendable {
    public static let shared = DownloadManager()

    /// key = remoteURL.absoluteString, value = 0.0...1.0
    public private(set) var activeProgress: [String: Double] = [:]
    private var activeTasks: [String: Task<URL, Error>] = [:]
    private let session: URLSession
    private let storage: StorageManager

    public init(session: URLSession = .shared, storage: StorageManager = .shared) {
        self.session = session
        self.storage = storage
    }

    public func download(
        from remoteURL: URL,
        suggestedFilename: String? = nil,
        authHeader: String? = nil,
        toTemporaryCache: Bool = false,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let key = remoteURL.absoluteString
        if let existing = activeTasks[key] {
            return try await existing.value
        }

        let task = Task<URL, Error> { [session, storage] in
            var request = URLRequest(url: remoteURL)
            request.httpMethod = "GET"
            if let authHeader {
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            }

            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw DownloadError.httpError(http.statusCode)
            }

            let expected = response.expectedContentLength
            storage.ensureDirectoriesExist()
            let fileName = (suggestedFilename ?? remoteURL.lastPathComponent)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = fileName.isEmpty ? "\(UUID().uuidString).cbz" : (fileName as NSString).lastPathComponent
            let destDir = toTemporaryCache ? storage.tempCacheDirectory : storage.localComicsDirectory
            let destURL = destDir.appendingPathComponent(safeName)

            let fm = FileManager.default
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            fm.createFile(atPath: destURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destURL)
            defer { try? handle.close() }

            var buffer = Data()
            buffer.reserveCapacity(65536)
            var received: Int64 = 0
            var lastReported = -1.0

            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                received += 1

                if buffer.count >= 65536 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)

                    if expected > 0 {
                        let ratio = min(max(Double(received) / Double(expected), 0), 1)
                        if ratio - lastReported >= 0.02 {
                            lastReported = ratio
                            await MainActor.run { self.activeProgress[key] = ratio }
                            onProgress?(ratio)
                        }
                    }
                }
            }

            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }

            await MainActor.run { self.activeProgress[key] = 1.0 }
            onProgress?(1.0)
            return destURL
        }

        await MainActor.run {
            self.activeProgress[key] = 0.0
            self.activeTasks[key] = task
        }

        defer {
            Task { @MainActor in
                self.activeTasks.removeValue(forKey: key)
                self.activeProgress.removeValue(forKey: key)
            }
        }

        return try await task.value
    }

    @MainActor
    public func cancel(url: URL) {
        let key = url.absoluteString
        activeTasks[key]?.cancel()
        activeTasks.removeValue(forKey: key)
        activeProgress.removeValue(forKey: key)
    }
}

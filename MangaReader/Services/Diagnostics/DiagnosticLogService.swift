import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

public struct DiagnosticUploadResult: Codable, Sendable, Equatable {
    public let id: String
    public let filename: String
    public let size: Int

    public init(id: String, filename: String, size: Int) {
        self.id = id
        self.filename = filename
        self.size = size
    }
}

public enum DiagnosticLogError: Error, LocalizedError, Equatable {
    case missingEndpointURL
    case invalidEndpointURL
    case missingUploadToken
    case serverRejected(statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingEndpointURL:
            return "请先配置日志上报接口地址"
        case .invalidEndpointURL:
            return "日志上报接口地址格式无效"
        case .missingUploadToken:
            return "请先在下方配置并保存上传 Token"
        case .serverRejected(let code, let message):
            if code == 401 {
                return "鉴权失败 (401)：请检查上传 Token 是否正确"
            }
            return "服务器拒绝上报 (HTTP \(code))：\(message)"
        case .invalidResponse:
            return "服务器返回格式无法解析"
        }
    }
}

/// 实机诊断日志服务：崩溃落盘、系统 OSLog 采集、ZIP 打包导出与一键上报
public final class DiagnosticLogService: @unchecked Sendable {
    public static let shared = DiagnosticLogService()

    /// 默认留空：开源版本不内置任何日志服务器，用户需自行填写上报地址。
    public static let defaultUploadEndpoint = ""
    private static let endpointDefaultsKey = "diagnostic.log.upload.endpoint"
    private static let tokenKeychainAccount = "diagnostic_log_upload_token"

    public let logger: AppLogger
    public let crashLogURL: URL
    private let keychain: KeychainService
    private let userDefaults: UserDefaults

    private static var crashHandlerInstalled = false

    public init(
        logger: AppLogger = .shared,
        keychain: KeychainService = .shared,
        userDefaults: UserDefaults = .standard
    ) {
        self.logger = logger
        self.crashLogURL = logger.logsDirectory.appendingPathComponent("last-crash.log")
        self.keychain = keychain
        self.userDefaults = userDefaults
    }

    // MARK: - Upload Config

    public var uploadEndpointURLString: String {
        get {
            let stored = userDefaults.string(forKey: Self.endpointDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : Self.defaultUploadEndpoint
        }
        set {
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.endpointDefaultsKey)
        }
    }

    public func loadUploadToken() -> String {
        keychain.loadSecret(forAccount: Self.tokenKeychainAccount) ?? ""
    }

    public func saveUploadToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            keychain.deleteSecret(forAccount: Self.tokenKeychainAccount)
        } else {
            try keychain.saveSecret(trimmed, forAccount: Self.tokenKeychainAccount)
        }
    }

    public var hasCrashLog: Bool {
        FileManager.default.fileExists(atPath: crashLogURL.path)
    }

    // MARK: - Crash Handler

    public func installCrashHandler() {
        guard !Self.crashHandlerInstalled else { return }
        Self.crashHandlerInstalled = true
        NSSetUncaughtExceptionHandler { exception in
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let report = """
            Timestamp: \(timestamp)
            Name: \(exception.name.rawValue)
            Reason: \(LogRedactor.redact(exception.reason ?? "Unknown"))
            CallStack:
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            let crashURL = DiagnosticLogService.shared.crashLogURL
            try? FileManager.default.createDirectory(
                at: crashURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? report.write(to: crashURL, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Stats & Cleanup

    public func totalLogSizeBytes() -> Int64 {
        logger.flush()
        let fm = FileManager.default
        let files = [logger.currentLogURL, logger.previousLogURL, crashLogURL]
        var total: Int64 = 0
        for file in files {
            if let attrs = try? fm.attributesOfItem(atPath: file.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    public func clearAllLogs() {
        logger.clearFiles()
        try? FileManager.default.removeItem(at: crashLogURL)
    }

    // MARK: - Export ZIP

    public func exportDiagnosticZip(
        userNote: String? = nil,
        includeOSLog: Bool = true
    ) throws -> URL {
        logger.flush()
        var entries: [ZipArchiveWriter.InputEntry] = []

        let deviceInfo = buildDeviceInfoSnapshot(userNote: userNote)
        entries.append(.init(name: "device-info.txt", data: Data(deviceInfo.utf8)))

        if let currentData = try? Data(contentsOf: logger.currentLogURL), !currentData.isEmpty {
            entries.append(.init(name: "app-current.log", data: currentData))
        }
        if let prevData = try? Data(contentsOf: logger.previousLogURL), !prevData.isEmpty {
            entries.append(.init(name: "app-prev.log", data: prevData))
        }
        if let crashData = try? Data(contentsOf: crashLogURL), !crashData.isEmpty {
            entries.append(.init(name: "last-crash.log", data: crashData))
        }
        if includeOSLog, let osLogText = collectRecentOSLog(minutes: 30, maxEntries: 2000), !osLogText.isEmpty {
            entries.append(.init(name: "oslog-session.log", data: Data(osLogText.utf8)))
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        // Parallel exports in the same second must not overwrite or delete each other.
        let uniqueSuffix = UUID().uuidString.prefix(8)
        let filename = "Taka-Logs-\(formatter.string(from: Date()))-\(uniqueSuffix).zip"
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try ZipArchiveWriter.writeStoreArchive(entries: entries, to: destination)
        return destination
    }

    // MARK: - One-Tap Upload

    public func uploadDiagnosticBundle(
        endpointURLString: String? = nil,
        token: String? = nil,
        userNote: String? = nil,
        includeOSLog: Bool = true,
        session: URLSession = .shared
    ) async throws -> DiagnosticUploadResult {
        let rawEndpoint = (endpointURLString ?? uploadEndpointURLString).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawEndpoint.isEmpty else {
            throw DiagnosticLogError.missingEndpointURL
        }
        guard let url = URL(string: rawEndpoint), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw DiagnosticLogError.invalidEndpointURL
        }

        let resolvedToken = (token ?? loadUploadToken()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedToken.isEmpty else {
            AppLogger.warning(.app, "诊断日志上报缺少 Token endpoint=\(url.host ?? "")\(url.path)")
            throw DiagnosticLogError.missingUploadToken
        }

        let zipURL = try exportDiagnosticZip(userNote: userNote, includeOSLog: includeOSLog)
        defer { try? FileManager.default.removeItem(at: zipURL) }
        let payload = try Data(contentsOf: zipURL)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(resolvedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        request.setValue(zipURL.lastPathComponent, forHTTPHeaderField: "X-Log-Filename")

        // 只记录主机与状态码，不记录 Token
        let endpointDesc = "\(url.host ?? "")\(url.path)"
        AppLogger.info(.app, "诊断日志上报开始 endpoint=\(endpointDesc) bytes=\(payload.count)")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.upload(for: request, from: payload)
        } catch {
            AppLogger.error(.app, "诊断日志上报请求失败 endpoint=\(endpointDesc)", error: error)
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw DiagnosticLogError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            AppLogger.warning(.app, "诊断日志上报被拒绝 status=\(http.statusCode) endpoint=\(endpointDesc)")
            throw DiagnosticLogError.serverRejected(statusCode: http.statusCode, message: bodyText)
        }
        guard let result = try? JSONDecoder().decode(DiagnosticUploadResult.self, from: data) else {
            throw DiagnosticLogError.invalidResponse
        }
        return result
    }

    // MARK: - Helpers

    public func buildDeviceInfoSnapshot(userNote: String? = nil) -> String {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let build = (info?["CFBundleVersion"] as? String) ?? "unknown"
        let bundleID = Bundle.main.bundleIdentifier ?? "com.ppwstack.mangareader"
        let breakdown = StorageManager.shared.calculateBreakdown()

        var sysInfo = utsname()
        uname(&sysInfo)
        let machine = withUnsafePointer(to: &sysInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }

        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let freeSpaceText: String = {
            if let values = try? StorageManager.shared.rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let bytes = values.volumeAvailableCapacityForImportantUsage {
                return StorageBreakdown.format(bytes)
            }
            return "unknown"
        }()

        var lines: [String] = [
            "=== Taka Diagnostic Snapshot ===",
            "GeneratedAt: \(ISO8601DateFormatter().string(from: Date()))",
            "App: \(bundleID) v\(version) (\(build))",
            "DeviceModel: \(machine)",
            "OS: \(osVersion)",
            "Locale: \(Locale.current.identifier)",
            "AvailableDisk: \(freeSpaceText)",
            "Storage.LocalComics: \(StorageBreakdown.format(breakdown.localComicsBytes))",
            "Storage.TempCache: \(StorageBreakdown.format(breakdown.tempCacheBytes))",
            "Storage.Thumbnails: \(StorageBreakdown.format(breakdown.thumbnailsBytes))",
            "HasLastCrashLog: \(hasCrashLog)"
        ]

        #if canImport(UIKit)
        if Thread.isMainThread {
            lines.append("DeviceName: \(UIDevice.current.model) / iOS \(UIDevice.current.systemVersion)")
        }
        #endif

        if let note = userNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append("")
            lines.append("=== User Note ===")
            lines.append(LogRedactor.redact(note))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func collectRecentOSLog(minutes: Double, maxEntries: Int) -> String? {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let start = store.position(date: Date().addingTimeInterval(-minutes * 60))
            let entries = try store.getEntries(at: start)
            let formatter = ISO8601DateFormatter()
            var lines: [String] = []
            lines.reserveCapacity(min(maxEntries, 512))
            for entry in entries {
                guard let logEntry = entry as? OSLogEntryLog else { continue }
                let line = "\(formatter.string(from: logEntry.date)) | \(logEntry.subsystem)/\(logEntry.category) | \(LogRedactor.redact(logEntry.composedMessage))"
                lines.append(line)
                if lines.count >= maxEntries { break }
            }
            return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        } catch {
            return "OSLogStore unavailable: \(error.localizedDescription)\n"
        }
    }
}

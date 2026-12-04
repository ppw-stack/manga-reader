import Foundation
import os

public enum LogLevel: String, CaseIterable, Codable, Sendable, Comparable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    public var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum LogCategory: String, CaseIterable, Codable, Sendable {
    case app = "App"
    case remote = "Remote"
    case archive = "Archive"
    case reader = "Reader"
    case wifi = "WiFi"
    case tracking = "Tracking"
    case metadata = "Metadata"
    case ai = "AI"
    case storage = "Storage"
    case auth = "Auth"
}

public struct DiagnosticLogEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let timestamp: String
    public let level: LogLevel
    public let category: LogCategory
    public let message: String
    public let rawLine: String

    public init(
        id: String = UUID().uuidString,
        timestamp: String,
        level: LogLevel,
        category: LogCategory,
        message: String,
        rawLine: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
        self.rawLine = rawLine
    }
}

/// 敏感信息自动脱敏器：确保导出或上报的诊断日志不泄露账号密码、Token 或 Cookie
public enum LogRedactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            // Authorization: Bearer xxx / Basic xxx
            (#"(?i)(Authorization\s*[:=]\s*(?:Bearer|Basic)\s+)[^\s,;\"']+"#, "$1***"),
            // Bearer xxx standalone
            (#"(?i)(Bearer\s+)[A-Za-z0-9\-._~+/=]{8,}"#, "$1***"),
            // Cookie / Set-Cookie
            (#"(?i)((?:Set-)?Cookie\s*[:=]\s*)[^\r\n]+"#, "$1***"),
            // URL embedded credentials: scheme://user:pass@host
            (#"([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+:)[^@\s/]+(@)"#, "$1***$2"),
            // key=value or "key":"value" for password / token / secret / apiKey / access_token
            (#"(?i)(\"?(?:password|passwd|pwd|token|access_token|refresh_token|api_?key|secret|client_secret)\"?\s*[:=]\s*\"?)[^\s,&\"'\}\]]+"#, "$1***")
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, template)
        }
    }()

    public static func redact(_ input: String) -> String {
        var result = input
        for (regex, template) in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
        }
        return result
    }
}

/// 双路结构化日志器：同步输出到系统 os.Logger 与本地滚动文件 (Application Support/MangaReader/Logs)
public final class AppLogger: @unchecked Sendable {
    public static let shared = AppLogger()

    public let logsDirectory: URL
    public let currentLogURL: URL
    public let previousLogURL: URL
    public let maxFileBytes: UInt64

    private let queue = DispatchQueue(label: "com.ppwstack.mangareader.applogger", qos: .utility)
    private let subsystem = "com.ppwstack.mangareader"
    private var osLoggers: [LogCategory: Logger] = [:]

    public init(
        logsDirectory: URL? = nil,
        maxFileBytes: UInt64 = 2 * 1024 * 1024
    ) {
        let dir = logsDirectory ?? StorageManager.shared.rootDirectory.appendingPathComponent("Logs", isDirectory: true)
        self.logsDirectory = dir
        self.currentLogURL = dir.appendingPathComponent("app-current.log")
        self.previousLogURL = dir.appendingPathComponent("app-prev.log")
        self.maxFileBytes = maxFileBytes
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    public static func debug(_ category: LogCategory, _ message: String) {
        shared.log(level: .debug, category: category, message: message)
    }

    public static func info(_ category: LogCategory, _ message: String) {
        shared.log(level: .info, category: category, message: message)
    }

    public static func warning(_ category: LogCategory, _ message: String) {
        shared.log(level: .warning, category: category, message: message)
    }

    public static func error(_ category: LogCategory, _ message: String, error: Error? = nil) {
        let full = if let error {
            "\(message) | error=\(error.localizedDescription) (\(String(reflecting: error)))"
        } else {
            message
        }
        shared.log(level: .error, category: category, message: full)
    }

    public func log(level: LogLevel, category: LogCategory, message: String) {
        let sanitized = LogRedactor.redact(message)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let timestamp = Self.iso8601Now()
        let line = "\(timestamp) | \(level.rawValue) | \(category.rawValue) | \(sanitized)\n"

        queue.async { [weak self] in
            guard let self else { return }
            self.emitToOSLog(level: level, category: category, message: sanitized)
            self.appendLineLocked(line)
        }
    }

    /// 阻塞等待队列中所有日志落盘（用于导出前、崩溃前与单元测试）
    public func flush() {
        queue.sync {}
    }

    public func readRecentEntries(
        limit: Int = 300,
        minimumLevel: LogLevel = .debug,
        category: LogCategory? = nil
    ) -> [DiagnosticLogEntry] {
        flush()
        return queue.sync {
            var lines: [String] = []
            if let prev = try? String(contentsOf: previousLogURL, encoding: .utf8) {
                lines.append(contentsOf: prev.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
            }
            if let curr = try? String(contentsOf: currentLogURL, encoding: .utf8) {
                lines.append(contentsOf: curr.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
            }

            let parsed: [DiagnosticLogEntry] = lines.enumerated().compactMap { index, raw in
                let parts = raw.components(separatedBy: " | ")
                guard parts.count >= 4,
                      let level = LogLevel(rawValue: parts[1]),
                      let cat = LogCategory(rawValue: parts[2]) else {
                    return nil
                }
                guard level >= minimumLevel else { return nil }
                if let category, cat != category { return nil }
                let msg = parts.dropFirst(3).joined(separator: " | ")
                return DiagnosticLogEntry(
                    id: "\(index)-\(parts[0])",
                    timestamp: parts[0],
                    level: level,
                    category: cat,
                    message: msg,
                    rawLine: raw
                )
            }

            if parsed.count <= limit {
                return Array(parsed.reversed())
            }
            return Array(parsed.suffix(limit).reversed())
        }
    }

    public func clearFiles() {
        queue.sync {
            let fm = FileManager.default
            try? fm.removeItem(at: currentLogURL)
            try? fm.removeItem(at: previousLogURL)
        }
    }

    private func emitToOSLog(level: LogLevel, category: LogCategory, message: String) {
        let logger: Logger
        if let cached = osLoggers[category] {
            logger = cached
        } else {
            let created = Logger(subsystem: subsystem, category: category.rawValue)
            osLoggers[category] = created
            logger = created
        }

        switch level {
        case .debug:
            logger.debug("\(message, privacy: .public)")
        case .info:
            logger.info("\(message, privacy: .public)")
        case .warning:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        }
    }

    private func appendLineLocked(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: currentLogURL.path),
           let fileSize = attrs[.size] as? UInt64,
           fileSize >= maxFileBytes {
            try? fm.removeItem(at: previousLogURL)
            try? fm.moveItem(at: currentLogURL, to: previousLogURL)
        }

        guard let data = line.data(using: .utf8) else { return }
        if !fm.fileExists(atPath: currentLogURL.path) {
            fm.createFile(atPath: currentLogURL.path, contents: data)
            return
        }

        if let handle = try? FileHandle(forWritingTo: currentLogURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private static func iso8601Now() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
}

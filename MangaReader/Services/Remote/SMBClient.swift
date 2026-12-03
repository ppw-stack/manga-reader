import Foundation
import AMSMB2
import zlib

public struct ParsedSMBAddress: Sendable, Equatable {
    public let serverURL: URL
    public let shareName: String?
    public let subpath: String

    public init(serverURL: URL, shareName: String?, subpath: String) {
        self.serverURL = serverURL
        self.shareName = shareName
        self.subpath = subpath
    }
}

public enum SMBClientError: Error, LocalizedError {
    case invalidURL(String)
    case managerInitFailed
    case shareNameRequired
    case fileSizeUnavailable
    case endOfCentralDirectoryNotFound
    case corruptedEntry(String)
    case unsupportedCompressionMethod(UInt16)
    case decompressionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "无效的 SMB 地址：\(raw)"
        case .managerInitFailed: return "无法初始化 SMB2 连接管理器"
        case .shareNameRequired: return "请先选择 SMB 共享目录"
        case .fileSizeUnavailable: return "无法获取 SMB 文件大小"
        case .endOfCentralDirectoryNotFound: return "未找到远端 CBZ Central Directory 索引"
        case .corruptedEntry(let name): return "SMB 压缩包条目损坏：\(name)"
        case .unsupportedCompressionMethod(let m): return "不支持的 ZIP 压缩算法 (\(m))"
        case .decompressionFailed(let c): return "Deflate 解压失败 (code \(c))"
        }
    }
}

/// 解析用户输入的各种 SMB 地址格式（如 smb://192.168.1.10、smb://192.168.1.10/Comics、192.168.1.10/Comics/A）
public enum SMBAddressParser {
    public static func parse(_ raw: String) throws -> ParsedSMBAddress {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SMBClientError.invalidURL(raw) }
        let withScheme = trimmed.lowercased().hasPrefix("smb://") ? trimmed : "smb://\(trimmed)"

        guard let encoded = withScheme.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .flatMap({ URL(string: $0) }) ?? URL(string: withScheme),
              let host = encoded.host, !host.isEmpty else {
            throw SMBClientError.invalidURL(raw)
        }

        var serverComps = URLComponents()
        serverComps.scheme = "smb"
        serverComps.host = host
        serverComps.port = encoded.port
        guard let serverURL = serverComps.url else {
            throw SMBClientError.invalidURL(raw)
        }

        let pathParts = encoded.path
            .split(separator: "/")
            .map { String($0).removingPercentEncoding ?? String($0) }
            .filter { !$0.isEmpty }

        if pathParts.isEmpty {
            return ParsedSMBAddress(serverURL: serverURL, shareName: nil, subpath: "")
        }
        let share = pathParts[0]
        let sub = pathParts.dropFirst().joined(separator: "/")
        return ParsedSMBAddress(serverURL: serverURL, shareName: share, subpath: sub)
    }

    public static func buildURL(serverURL: URL, shareName: String, subpath: String = "") -> String {
        var base = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedShare = shareName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? shareName
        base += "/\(encodedShare)"
        if !subpath.isEmpty {
            let encodedSub = subpath
                .split(separator: "/")
                .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            base += "/\(encodedSub)"
        }
        return base
    }
}

/// 原生 SMB 2/3 客户端（基于 AMSMB2 / libsmb2，支持共享枚举、多级目录浏览与离线下载）
public final class SMBClient: Sendable {
    public init() {}

    public static func makeCredential(username: String?, password: String?) -> URLCredential? {
        guard let username, !username.isEmpty else { return nil }
        return URLCredential(user: username, password: password ?? "", persistence: .forSession)
    }

    public func listDirectory(
        urlString: String,
        username: String? = nil,
        password: String? = nil
    ) async throws -> [RemoteDirectoryItem] {
        let parsed = try SMBAddressParser.parse(urlString)
        let credential = Self.makeCredential(username: username, password: password)
        guard let manager = SMB2Manager(url: parsed.serverURL, credential: credential) else {
            throw SMBClientError.managerInitFailed
        }

        // 未指定共享名时，枚举 NAS 全部可见共享目录
        guard let shareName = parsed.shareName else {
            let shares = try await manager.listShares(enumerateHidden: false)
            return shares
                .filter { !$0.name.hasSuffix("$") }
                .map { share in
                    RemoteDirectoryItem(
                        href: SMBAddressParser.buildURL(serverURL: parsed.serverURL, shareName: share.name),
                        name: share.name,
                        isDirectory: true,
                        contentLength: 0
                    )
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        try await manager.connectShare(name: shareName)
        defer {
            Task { try? await manager.disconnectShare(gracefully: true) }
        }

        let rawEntries = try await manager.contentsOfDirectory(atPath: parsed.subpath, recursive: false)
        var results: [RemoteDirectoryItem] = []

        for attrs in rawEntries {
            guard let name = attrs[.nameKey] as? String,
                  name != ".", name != "..",
                  !ArchiveEntryFilter.isJunkPath(name) else {
                continue
            }
            let resourceType = attrs[.fileResourceTypeKey] as? URLFileResourceType
            let isDir = (resourceType == .directory)
            let size = (attrs[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
            let nextSubpath = parsed.subpath.isEmpty ? name : "\(parsed.subpath)/\(name)"
            let href = SMBAddressParser.buildURL(serverURL: parsed.serverURL, shareName: shareName, subpath: nextSubpath)

            results.append(
                RemoteDirectoryItem(
                    href: href,
                    name: name,
                    isDirectory: isDir,
                    contentLength: size
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public func downloadFile(
        urlString: String,
        username: String? = nil,
        password: String? = nil,
        to destinationURL: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let parsed = try SMBAddressParser.parse(urlString)
        guard let shareName = parsed.shareName else { throw SMBClientError.shareNameRequired }
        let credential = Self.makeCredential(username: username, password: password)
        guard let manager = SMB2Manager(url: parsed.serverURL, credential: credential) else {
            throw SMBClientError.managerInitFailed
        }

        try await manager.connectShare(name: shareName)
        defer {
            Task { try? await manager.disconnectShare(gracefully: true) }
        }

        try await manager.downloadItem(atPath: parsed.subpath, to: destinationURL) { bytes, total in
            if total > 0 {
                let ratio = min(max(Double(bytes) / Double(total), 0), 1)
                onProgress?(ratio)
            }
            return true
        }
        onProgress?(1.0)
    }

    public func testConnection(
        urlString: String,
        username: String? = nil,
        password: String? = nil
    ) async -> ConnectivityResult {
        let start = Date()
        do {
            let parsed = try SMBAddressParser.parse(urlString)
            let credential = Self.makeCredential(username: username, password: password)
            guard let manager = SMB2Manager(url: parsed.serverURL, credential: credential) else {
                return .offline(reason: "无法初始化 SMB2 管理器")
            }
            if let share = parsed.shareName {
                try await manager.connectShare(name: share)
                try? await manager.disconnectShare(gracefully: true)
            } else {
                _ = try await manager.listShares(enumerateHidden: false)
            }
            let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
            return .online(latencyMs: ms)
        } catch {
            AppLogger.error(.remote, "SMB connection test failed url=\(urlString)", error: error)
            return .offline(reason: error.localizedDescription)
        }
    }
}

/// 基于 AMSMB2 字节区间读取的 SMB 远端 CBZ / ZIP 真·流式直读器
public final class SMBZipArchiveReader: @unchecked Sendable {
    public let urlString: String
    public let fileSize: UInt64
    public let allEntries: [ZipEntry]
    public let imageEntries: [ZipEntry]
    public let comicInfoEntry: ZipEntry?

    private let manager: SMB2Manager
    private let subpath: String

    private static let eocdSignature: UInt32 = 0x06054B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    private static let localHeaderSignature: UInt32 = 0x04034B50

    private init(
        urlString: String,
        manager: SMB2Manager,
        subpath: String,
        fileSize: UInt64,
        allEntries: [ZipEntry]
    ) {
        self.urlString = urlString
        self.manager = manager
        self.subpath = subpath
        self.fileSize = fileSize
        self.allEntries = allEntries
        self.imageEntries = allEntries
            .filter { ArchiveEntryFilter.isImageEntry($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        self.comicInfoEntry = allEntries.first { ArchiveEntryFilter.isComicInfoXML($0.path) }
    }

    deinit {
        let mgr = manager
        Task { try? await mgr.disconnectShare(gracefully: true) }
    }

    public var pageCount: Int { imageEntries.count }

    public static func open(
        urlString: String,
        username: String? = nil,
        password: String? = nil
    ) async throws -> SMBZipArchiveReader {
        let parsed = try SMBAddressParser.parse(urlString)
        guard let shareName = parsed.shareName else { throw SMBClientError.shareNameRequired }
        let credential = SMBClient.makeCredential(username: username, password: password)
        guard let manager = SMB2Manager(url: parsed.serverURL, credential: credential) else {
            throw SMBClientError.managerInitFailed
        }

        try await manager.connectShare(name: shareName)
        let attrs = try await manager.attributesOfItem(atPath: parsed.subpath)
        guard let sizeNum = attrs[.fileSizeKey] as? NSNumber else {
            throw SMBClientError.fileSizeUnavailable
        }
        let totalSize = sizeNum.uint64Value
        guard totalSize >= 22 else { throw SMBClientError.fileSizeUnavailable }

        let tailSize = min(totalSize, 65557)
        let tailStart = totalSize - tailSize
        let tail = try await manager.contents(atPath: parsed.subpath, range: tailStart..<totalSize)

        var eocdOffsetInTail: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.smbReadUInt32LE(at: i) == eocdSignature {
                eocdOffsetInTail = i
                break
            }
        }
        guard let eocdIdx = eocdOffsetInTail else {
            throw SMBClientError.endOfCentralDirectoryNotFound
        }

        let cdSize = UInt64(tail.smbReadUInt32LE(at: eocdIdx + 12))
        let cdOffset = UInt64(tail.smbReadUInt32LE(at: eocdIdx + 16))
        guard cdSize > 0, cdOffset + cdSize <= totalSize else {
            throw SMBClientError.endOfCentralDirectoryNotFound
        }

        let cdData: Data
        if cdOffset >= tailStart {
            let localStart = Int(cdOffset - tailStart)
            cdData = tail.subdata(in: localStart..<(localStart + Int(cdSize)))
        } else {
            cdData = try await manager.contents(atPath: parsed.subpath, range: cdOffset..<(cdOffset + cdSize))
        }

        let entries = parseCentralDirectory(cdData)
        return SMBZipArchiveReader(
            urlString: urlString,
            manager: manager,
            subpath: parsed.subpath,
            fileSize: totalSize,
            allEntries: entries
        )
    }

    public func readImageData(at index: Int) async throws -> Data {
        guard index >= 0, index < imageEntries.count else {
            throw SMBClientError.corruptedEntry("index \(index)")
        }
        return try await readEntryData(imageEntries[index])
    }

    public func readEntryData(_ entry: ZipEntry) async throws -> Data {
        let localStart = UInt64(entry.localHeaderOffset)
        let prefetchEnd = min(fileSize, localStart + 30 + 512 + UInt64(entry.compressedSize))
        let chunk = try await manager.contents(atPath: subpath, range: localStart..<prefetchEnd)
        guard chunk.count >= 30, chunk.smbReadUInt32LE(at: 0) == Self.localHeaderSignature else {
            throw SMBClientError.corruptedEntry(entry.path)
        }

        let nameLen = Int(chunk.smbReadUInt16LE(at: 26))
        let extraLen = Int(chunk.smbReadUInt16LE(at: 28))
        let dataStartInChunk = 30 + nameLen + extraLen
        let dataEndInChunk = dataStartInChunk + Int(entry.compressedSize)

        let compressedData: Data
        if dataEndInChunk <= chunk.count {
            compressedData = chunk.subdata(in: dataStartInChunk..<dataEndInChunk)
        } else {
            let exactStart = localStart + UInt64(dataStartInChunk)
            let exactEnd = exactStart + UInt64(entry.compressedSize)
            compressedData = try await manager.contents(atPath: subpath, range: exactStart..<exactEnd)
        }

        switch entry.compressionMethod {
        case 0:
            return compressedData
        case 8:
            return try Self.inflateRawDeflate(compressedData, expectedSize: Int(entry.uncompressedSize))
        default:
            throw SMBClientError.unsupportedCompressionMethod(entry.compressionMethod)
        }
    }

    private static func parseCentralDirectory(_ cdData: Data) -> [ZipEntry] {
        var entries: [ZipEntry] = []
        var cursor = 0
        while cursor + 46 <= cdData.count {
            guard cdData.smbReadUInt32LE(at: cursor) == centralDirSignature else { break }
            let method = cdData.smbReadUInt16LE(at: cursor + 10)
            let compSize = cdData.smbReadUInt32LE(at: cursor + 20)
            let uncompSize = cdData.smbReadUInt32LE(at: cursor + 24)
            let nameLen = Int(cdData.smbReadUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.smbReadUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.smbReadUInt16LE(at: cursor + 32))
            let localOffset = cdData.smbReadUInt32LE(at: cursor + 42)

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdData.count else { break }
            let nameData = cdData.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .shiftJIS)
                ?? String(decoding: nameData, as: UTF8.self)

            entries.append(
                ZipEntry(
                    path: name,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                )
            )
            cursor = nameEnd + extraLen + commentLen
        }
        return entries
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { throw SMBClientError.decompressionFailed(initStatus) }
        defer { inflateEnd(&stream) }

        var output = Data(count: max(expectedSize, 4096))
        var status: Int32 = Z_OK
        compressed.withUnsafeBytes { (srcPtr: UnsafeRawBufferPointer) in
            guard let baseSrc = srcPtr.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseSrc)
            stream.avail_in = uInt(compressed.count)
            while status == Z_OK {
                let written = Int(stream.total_out)
                if written >= output.count {
                    output.count += max(expectedSize / 2, 16384)
                }
                let remaining = output.count - written
                output.withUnsafeMutableBytes { (dstPtr: UnsafeMutableRawBufferPointer) in
                    guard let baseDst = dstPtr.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_out = baseDst.advanced(by: written)
                    stream.avail_out = uInt(remaining)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
            }
        }
        guard status == Z_STREAM_END else { throw SMBClientError.decompressionFailed(status) }
        output.count = Int(stream.total_out)
        return output
    }
}

private extension Data {
    func smbReadUInt16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func smbReadUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}

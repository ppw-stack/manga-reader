import Foundation
import zlib

public enum RemoteZipError: Error, LocalizedError {
    case rangeRequestsUnsupported
    case invalidContentLength
    case httpError(Int)
    case endOfCentralDirectoryNotFound
    case corruptedEntry(String)
    case unsupportedCompressionMethod(UInt16)
    case decompressionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .rangeRequestsUnsupported: return "远端服务器不支持 HTTP Range 分块直读"
        case .invalidContentLength: return "无法获取远端 CBZ 文件总大小"
        case .httpError(let code): return "远端服务器返回错误 (HTTP \(code))"
        case .endOfCentralDirectoryNotFound: return "未找到远端 ZIP Central Directory 索引"
        case .corruptedEntry(let name): return "远端压缩包条目损坏：\(name)"
        case .unsupportedCompressionMethod(let m): return "不支持的 ZIP 压缩算法 (\(m))"
        case .decompressionFailed(let c): return "Deflate 解压失败 (code \(c))"
        }
    }
}

/// 基于 HTTP Range 的远端 CBZ / ZIP 真·流式直读解析器 (SPEC §2.1 & Sprint 2)
/// 仅下载末尾 64KB EOCD + Central Directory 索引，翻页时按需请求单页压缩字节区间，无需整包下载。
public final class RemoteZipArchiveReader: @unchecked Sendable {
    public let url: URL
    public let authHeader: String?
    public let fileSize: Int64
    public let allEntries: [ZipEntry]
    public let imageEntries: [ZipEntry]
    public let comicInfoEntry: ZipEntry?

    private let session: URLSession

    private static let eocdSignature: UInt32 = 0x06054B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    private static let localHeaderSignature: UInt32 = 0x04034B50

    private init(
        url: URL,
        authHeader: String?,
        fileSize: Int64,
        allEntries: [ZipEntry],
        session: URLSession
    ) {
        self.url = url
        self.authHeader = authHeader
        self.fileSize = fileSize
        self.allEntries = allEntries
        self.imageEntries = allEntries
            .filter { ArchiveEntryFilter.isImageEntry($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        self.comicInfoEntry = allEntries.first { ArchiveEntryFilter.isComicInfoXML($0.path) }
        self.session = session
    }

    public var pageCount: Int { imageEntries.count }

    /// 打开远端 CBZ（仅通过 2 次小范围 HTTP Range 请求解析目录索引）
    public static func open(
        url: URL,
        authHeader: String? = nil,
        session: URLSession = .shared
    ) async throws -> RemoteZipArchiveReader {
        let totalSize = try await fetchFileSize(url: url, authHeader: authHeader, session: session)
        guard totalSize >= 22 else { throw RemoteZipError.invalidContentLength }

        let tailSize = min(totalSize, 65557)
        let tailStart = totalSize - tailSize
        let tail = try await fetchRange(
            url: url,
            range: tailStart...(totalSize - 1),
            authHeader: authHeader,
            session: session
        )

        var eocdOffsetInTail: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.readUInt32LE(at: i) == eocdSignature {
                eocdOffsetInTail = i
                break
            }
        }
        guard let eocdIdx = eocdOffsetInTail else {
            throw RemoteZipError.endOfCentralDirectoryNotFound
        }

        let cdSize = Int64(tail.readUInt32LE(at: eocdIdx + 12))
        let cdOffset = Int64(tail.readUInt32LE(at: eocdIdx + 16))
        guard cdSize > 0, cdOffset >= 0, cdOffset + cdSize <= totalSize else {
            throw RemoteZipError.endOfCentralDirectoryNotFound
        }

        // 若 Central Directory 已经落在刚才拉取的 tail 缓冲区内，零额外网络请求！
        let cdData: Data
        if cdOffset >= tailStart {
            let localStart = Int(cdOffset - tailStart)
            let localEnd = localStart + Int(cdSize)
            cdData = tail.subdata(in: localStart..<localEnd)
        } else {
            cdData = try await fetchRange(
                url: url,
                range: cdOffset...(cdOffset + cdSize - 1),
                authHeader: authHeader,
                session: session
            )
        }

        let entries = parseCentralDirectoryEntries(from: cdData)
        return RemoteZipArchiveReader(
            url: url,
            authHeader: authHeader,
            fileSize: totalSize,
            allEntries: entries,
            session: session
        )
    }

    public func readImageData(at index: Int) async throws -> Data {
        guard index >= 0, index < imageEntries.count else {
            throw RemoteZipError.corruptedEntry("index \(index)")
        }
        return try await readEntryData(imageEntries[index])
    }

    public func readComicInfoData() async throws -> Data? {
        guard let entry = comicInfoEntry else { return nil }
        return try await readEntryData(entry)
    }

    public func readEntryData(_ entry: ZipEntry) async throws -> Data {
        let localStart = Int64(entry.localHeaderOffset)
        // 一次拉取 localHeader (30B) + 最大额外头预估 (512B) + 压缩数据，避免多一次 RTT
        let prefetchEnd = min(fileSize - 1, localStart + 30 + 512 + Int64(entry.compressedSize))
        let chunk = try await Self.fetchRange(
            url: url,
            range: localStart...prefetchEnd,
            authHeader: authHeader,
            session: session
        )
        guard chunk.count >= 30, chunk.readUInt32LE(at: 0) == Self.localHeaderSignature else {
            throw RemoteZipError.corruptedEntry(entry.path)
        }

        let nameLen = Int(chunk.readUInt16LE(at: 26))
        let extraLen = Int(chunk.readUInt16LE(at: 28))
        let dataStartInChunk = 30 + nameLen + extraLen
        let dataEndInChunk = dataStartInChunk + Int(entry.compressedSize)

        let compressedData: Data
        if dataEndInChunk <= chunk.count {
            compressedData = chunk.subdata(in: dataStartInChunk..<dataEndInChunk)
        } else {
            let exactStart = localStart + Int64(dataStartInChunk)
            let exactEnd = exactStart + Int64(entry.compressedSize) - 1
            compressedData = try await Self.fetchRange(
                url: url,
                range: exactStart...exactEnd,
                authHeader: authHeader,
                session: session
            )
        }

        switch entry.compressionMethod {
        case 0:
            return compressedData
        case 8:
            return try Self.inflateRawDeflate(compressedData, expectedSize: Int(entry.uncompressedSize))
        default:
            throw RemoteZipError.unsupportedCompressionMethod(entry.compressionMethod)
        }
    }

    // MARK: - HTTP Range Helpers

    private static func fetchFileSize(url: URL, authHeader: String?, session: URLSession) async throws -> Int64 {
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        if let authHeader { headReq.setValue(authHeader, forHTTPHeaderField: "Authorization") }

        let (_, resp) = try await session.data(for: headReq)
        if let http = resp as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                throw RemoteZipError.httpError(http.statusCode)
            }
            if http.expectedContentLength > 0 {
                return http.expectedContentLength
            }
            if let lenStr = http.value(forHTTPHeaderField: "Content-Length"), let len = Int64(lenStr), len > 0 {
                return len
            }
        }

        // 回退：发送 bytes=0-0 从 Content-Range 读取总长度
        var probeReq = URLRequest(url: url)
        probeReq.httpMethod = "GET"
        probeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        if let authHeader { probeReq.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        let (_, probeResp) = try await session.data(for: probeReq)
        if let http = probeResp as? HTTPURLResponse,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/"),
           let total = Int64(contentRange[contentRange.index(after: slash)...]) {
            return total
        }
        throw RemoteZipError.invalidContentLength
    }

    private static func fetchRange(
        url: URL,
        range: ClosedRange<Int64>,
        authHeader: String?,
        session: URLSession
    ) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        if let authHeader { req.setValue(authHeader, forHTTPHeaderField: "Authorization") }

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse {
            guard http.statusCode == 206 || http.statusCode == 200 else {
                throw RemoteZipError.httpError(http.statusCode)
            }
        }
        return data
    }

    private static func parseCentralDirectoryEntries(from cdData: Data) -> [ZipEntry] {
        var entries: [ZipEntry] = []
        var cursor = 0
        while cursor + 46 <= cdData.count {
            guard cdData.readUInt32LE(at: cursor) == centralDirSignature else { break }
            let method = cdData.readUInt16LE(at: cursor + 10)
            let compSize = cdData.readUInt32LE(at: cursor + 20)
            let uncompSize = cdData.readUInt32LE(at: cursor + 24)
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32))
            let localOffset = cdData.readUInt32LE(at: cursor + 42)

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
        guard initStatus == Z_OK else { throw RemoteZipError.decompressionFailed(initStatus) }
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
        guard status == Z_STREAM_END else { throw RemoteZipError.decompressionFailed(status) }
        output.count = Int(stream.total_out)
        return output
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}

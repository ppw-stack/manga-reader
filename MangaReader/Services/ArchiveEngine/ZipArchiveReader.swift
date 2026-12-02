import Foundation
import zlib

public enum ZipArchiveError: Error, LocalizedError {
    case invalidArchive
    case endOfCentralDirectoryNotFound
    case unsupportedCompressionMethod(UInt16)
    case corruptedEntry(String)
    case decompressionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无效的 ZIP / CBZ 压缩包"
        case .endOfCentralDirectoryNotFound: return "未找到 ZIP Central Directory 索引"
        case .unsupportedCompressionMethod(let method): return "不支持的 ZIP 压缩算法 (\(method))"
        case .corruptedEntry(let name): return "压缩包条目损坏：\(name)"
        case .decompressionFailed(let code): return "Deflate 解压失败 (code \(code))"
        }
    }
}

public struct ZipEntry: Sendable, Hashable {
    public let path: String
    public let compressionMethod: UInt16
    public let compressedSize: UInt32
    public let uncompressedSize: UInt32
    public let localHeaderOffset: UInt32
}

/// 基于 Central Directory 的 ZIP / CBZ 随机访问解析器（无需全量解压）
public final class ZipArchiveReader: @unchecked Sendable {
    public let fileURL: URL
    public let allEntries: [ZipEntry]
    public let imageEntries: [ZipEntry]
    public let comicInfoEntry: ZipEntry?

    private static let eocdSignature: UInt32 = 0x06054B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    private static let localHeaderSignature: UInt32 = 0x04034B50

    public init(url: URL) throws {
        self.fileURL = url
        let parsed = try Self.readCentralDirectory(from: url)
        self.allEntries = parsed
        let filteredImages = parsed.filter { ArchiveEntryFilter.isImageEntry($0.path) }
        self.imageEntries = filteredImages.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        self.comicInfoEntry = parsed.first { ArchiveEntryFilter.isComicInfoXML($0.path) }
    }

    public var pageCount: Int { imageEntries.count }

    /// 随机读取指定页码（0-based）的原始图片字节
    public func readImageData(at index: Int) throws -> Data {
        guard index >= 0, index < imageEntries.count else {
            throw ZipArchiveError.corruptedEntry("index \(index)")
        }
        return try readEntryData(imageEntries[index])
    }

    /// 读取 ComicInfo.xml（若存在）
    public func readComicInfoData() throws -> Data? {
        guard let entry = comicInfoEntry else { return nil }
        return try readEntryData(entry)
    }

    public func readEntryData(_ entry: ZipEntry) throws -> Data {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: UInt64(entry.localHeaderOffset))
        guard let localHeader = try handle.read(upToCount: 30), localHeader.count == 30 else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }
        guard localHeader.readUInt32LE(at: 0) == Self.localHeaderSignature else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }

        let nameLength = Int(localHeader.readUInt16LE(at: 26))
        let extraLength = Int(localHeader.readUInt16LE(at: 28))
        let dataOffset = UInt64(entry.localHeaderOffset) + 30 + UInt64(nameLength) + UInt64(extraLength)
        try handle.seek(toOffset: dataOffset)

        let compressedData = try handle.read(upToCount: Int(entry.compressedSize)) ?? Data()
        guard compressedData.count == Int(entry.compressedSize) else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }

        switch entry.compressionMethod {
        case 0: // Stored
            return compressedData
        case 8: // Deflated
            return try Self.inflateRawDeflate(compressedData, expectedSize: Int(entry.uncompressedSize))
        default:
            throw ZipArchiveError.unsupportedCompressionMethod(entry.compressionMethod)
        }
    }

    // MARK: - Central Directory Parser

    private static func readCentralDirectory(from url: URL) throws -> [ZipEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipArchiveError.invalidArchive }

        let maxSearchWindow = min(fileSize, 65557)
        let windowStart = fileSize - maxSearchWindow
        try handle.seek(toOffset: windowStart)
        guard let tail = try handle.read(upToCount: Int(maxSearchWindow)), tail.count >= 22 else {
            throw ZipArchiveError.endOfCentralDirectoryNotFound
        }

        var eocdOffsetInTail: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.readUInt32LE(at: i) == eocdSignature {
                eocdOffsetInTail = i
                break
            }
        }
        guard let eocdIdx = eocdOffsetInTail else {
            throw ZipArchiveError.endOfCentralDirectoryNotFound
        }

        let totalEntries = Int(tail.readUInt16LE(at: eocdIdx + 10))
        let cdSize = Int(tail.readUInt32LE(at: eocdIdx + 12))
        let cdOffset = UInt64(tail.readUInt32LE(at: eocdIdx + 16))

        try handle.seek(toOffset: cdOffset)
        guard let cdData = try handle.read(upToCount: cdSize), cdData.count == cdSize else {
            throw ZipArchiveError.invalidArchive
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(totalEntries)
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
        guard initStatus == Z_OK else {
            throw ZipArchiveError.decompressionFailed(initStatus)
        }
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

        guard status == Z_STREAM_END else {
            throw ZipArchiveError.decompressionFailed(status)
        }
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

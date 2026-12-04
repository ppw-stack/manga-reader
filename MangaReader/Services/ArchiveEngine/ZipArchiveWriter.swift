import Foundation
import zlib

public enum ZipArchiveWriterError: Error, LocalizedError {
    case archiveTooLargeForZip32
    case alreadyFinalized

    public var errorDescription: String? {
        switch self {
        case .archiveTooLargeForZip32:
            return "输出归档体积超过 ZIP32 4GB 上限"
        case .alreadyFinalized:
            return "归档写入器已结束写入"
        }
    }
}

/// 流式无损 ZIP Store 写入器：逐页直写磁盘，避免大卷全量超分时在内存中缓存整本漫画导致 OOM
public final class StreamingZipArchiveWriter {
    public let destinationURL: URL
    private let handle: FileHandle
    private var centralDirectory = Data()
    private var currentOffset: UInt64 = 0
    private var entryCount: UInt16 = 0
    private var isFinalized = false

    public init(destinationURL: URL) throws {
        self.destinationURL = destinationURL
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        fm.createFile(atPath: destinationURL.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: destinationURL)
    }

    deinit {
        if !isFinalized {
            try? handle.close()
        }
    }

    public func appendEntry(name: String, data: Data) throws {
        guard !isFinalized else { throw ZipArchiveWriterError.alreadyFinalized }
        guard entryCount < UInt16.max else { throw ZipArchiveWriterError.archiveTooLargeForZip32 }

        let nameData = Data(name.utf8)
        let crc = Self.computeCRC32(data)
        let sizeU64 = UInt64(data.count)
        let localHeaderLen = UInt64(30 + nameData.count)
        guard currentOffset + localHeaderLen + sizeU64 < UInt64(UInt32.max),
              sizeU64 <= UInt64(UInt32.max) else {
            throw ZipArchiveWriterError.archiveTooLargeForZip32
        }

        let size = UInt32(sizeU64)
        let offset32 = UInt32(currentOffset)

        // Local File Header (30 bytes + name)
        var localHeader = Data(capacity: 30 + nameData.count)
        localHeader.appendUInt32LE(0x04034B50) // signature
        localHeader.appendUInt16LE(20)         // version needed
        localHeader.appendUInt16LE(0x0800)     // UTF-8 filename flag
        localHeader.appendUInt16LE(0)          // compression method = 0 (Store)
        localHeader.appendUInt16LE(0)          // mod time
        localHeader.appendUInt16LE(0)          // mod date
        localHeader.appendUInt32LE(crc)
        localHeader.appendUInt32LE(size)       // compressed size
        localHeader.appendUInt32LE(size)       // uncompressed size
        localHeader.appendUInt16LE(UInt16(nameData.count))
        localHeader.appendUInt16LE(0)          // extra length
        localHeader.append(nameData)

        try handle.write(contentsOf: localHeader)
        if !data.isEmpty {
            try handle.write(contentsOf: data)
        }

        // Central Directory Entry (46 bytes + name)
        centralDirectory.appendUInt32LE(0x02014B50) // signature
        centralDirectory.appendUInt16LE(20)         // version made by
        centralDirectory.appendUInt16LE(20)         // version needed
        centralDirectory.appendUInt16LE(0x0800)     // UTF-8 flag
        centralDirectory.appendUInt16LE(0)          // method = Store
        centralDirectory.appendUInt16LE(0)          // mod time
        centralDirectory.appendUInt16LE(0)          // mod date
        centralDirectory.appendUInt32LE(crc)
        centralDirectory.appendUInt32LE(size)
        centralDirectory.appendUInt32LE(size)
        centralDirectory.appendUInt16LE(UInt16(nameData.count))
        centralDirectory.appendUInt16LE(0)          // extra len
        centralDirectory.appendUInt16LE(0)          // comment len
        centralDirectory.appendUInt16LE(0)          // disk start
        centralDirectory.appendUInt16LE(0)          // internal attr
        centralDirectory.appendUInt32LE(0)          // external attr
        centralDirectory.appendUInt32LE(offset32)
        centralDirectory.append(nameData)

        currentOffset += localHeaderLen + sizeU64
        entryCount &+= 1
    }

    public func finalize() throws {
        guard !isFinalized else { return }
        defer {
            isFinalized = true
            try? handle.close()
        }

        guard currentOffset + UInt64(centralDirectory.count) < UInt64(UInt32.max) else {
            throw ZipArchiveWriterError.archiveTooLargeForZip32
        }

        let cdOffset = UInt32(currentOffset)
        let cdSize = UInt32(centralDirectory.count)
        try handle.write(contentsOf: centralDirectory)

        // End of Central Directory (22 bytes)
        var eocd = Data(capacity: 22)
        eocd.appendUInt32LE(0x06054B50)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(entryCount)
        eocd.appendUInt16LE(entryCount)
        eocd.appendUInt32LE(cdSize)
        eocd.appendUInt32LE(cdOffset)
        eocd.appendUInt16LE(0)
        try handle.write(contentsOf: eocd)
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        if data.isEmpty { return 0 }
        return data.withUnsafeBytes { ptr in
            guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(crc32(0, base, uInt(data.count)))
        }
    }
}

/// 无损 ZIP Store 打包器（用于将 CBR/RAR 或散图无损重打包为随机访问 CBZ，零重新压缩画质损失，Sprint 3）
public enum ZipArchiveWriter {
    public struct InputEntry: Sendable {
        public let name: String
        public let data: Data

        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public static func writeStoreArchive(entries: [InputEntry], to destinationURL: URL) throws {
        let writer = try StreamingZipArchiveWriter(destinationURL: destinationURL)
        for entry in entries {
            try writer.appendEntry(name: entry.name, data: entry.data)
        }
        try writer.finalize()
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

import Foundation
import zlib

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
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var centralDirectory = Data()
        var currentOffset: UInt32 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = computeCRC32(entry.data)
            let size = UInt32(entry.data.count)

            // Local File Header (30 bytes + name)
            var localHeader = Data()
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
            try handle.write(contentsOf: entry.data)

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
            centralDirectory.appendUInt32LE(currentOffset)
            centralDirectory.append(nameData)

            currentOffset &+= UInt32(localHeader.count) &+ size
        }

        let cdOffset = currentOffset
        let cdSize = UInt32(centralDirectory.count)
        try handle.write(contentsOf: centralDirectory)

        // End of Central Directory (22 bytes)
        var eocd = Data()
        eocd.appendUInt32LE(0x06054B50)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(UInt16(entries.count))
        eocd.appendUInt16LE(UInt16(entries.count))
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

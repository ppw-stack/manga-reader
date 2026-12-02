import Foundation

public enum DetectedArchiveFormat: String, Sendable, Equatable {
    case zip
    case rar
    case pdf
    case sevenZip
    case unknown

    public var displayFormatTag: String {
        switch self {
        case .zip: return "CBZ"
        case .rar: return "CBR"
        case .pdf: return "PDF"
        case .sevenZip: return "7Z"
        case .unknown: return "FILE"
        }
    }

    public var supportsRandomAccessStreaming: Bool {
        switch self {
        case .zip, .pdf: return true
        case .rar, .sevenZip, .unknown: return false
        }
    }
}

public enum ArchiveEntryFilter {
    public static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "avif", "gif", "bmp", "tif", "tiff"
    ]

    /// 通过文件头魔数嗅探真实格式，防止误改后缀为 .cbz 的 RAR 包导致解析失败 (SPEC §7.3)
    public static func sniffFormat(data: Data) -> DetectedArchiveFormat {
        guard data.count >= 4 else { return .unknown }
        let bytes = [UInt8](data.prefix(8))

        // ZIP / CBZ: PK\x03\x04 or PK\x05\x06 or PK\x07\x08
        if bytes[0] == 0x50, bytes[1] == 0x4B,
           (bytes[2] == 0x03 && bytes[3] == 0x04) ||
           (bytes[2] == 0x05 && bytes[3] == 0x06) ||
           (bytes[2] == 0x07 && bytes[3] == 0x08) {
            return .zip
        }

        // RAR4 / RAR5: "Rar!\x1A\x07"
        if bytes.count >= 6,
           bytes[0] == 0x52, bytes[1] == 0x61, bytes[2] == 0x72, bytes[3] == 0x21,
           bytes[4] == 0x1A, bytes[5] == 0x07 {
            return .rar
        }

        // PDF: "%PDF-"
        if bytes.count >= 5,
           bytes[0] == 0x25, bytes[1] == 0x50, bytes[2] == 0x44, bytes[3] == 0x46, bytes[4] == 0x2D {
            return .pdf
        }

        // 7z: 37 7A BC AF 27 1C
        if bytes.count >= 6,
           bytes[0] == 0x37, bytes[1] == 0x7A, bytes[2] == 0xBC, bytes[3] == 0xAF,
           bytes[4] == 0x27, bytes[5] == 0x1C {
            return .sevenZip
        }

        return .unknown
    }

    public static func sniffFormat(at url: URL) throws -> DetectedArchiveFormat {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 8) ?? Data()
        return sniffFormat(data: header)
    }

    /// 过滤 __MACOSX/、._*、.DS_Store 等系统垃圾文件 (SPEC §7.3)
    public static func isJunkPath(_ path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/").map(String.init)
        guard let last = components.last, !last.isEmpty else { return true }
        if normalized.hasSuffix("/") { return true }
        if components.contains("__MACOSX") { return true }
        if last.hasPrefix("._") { return true }
        let lower = last.lowercased()
        if lower == ".ds_store" || lower == "thumbs.db" || lower == "desktop.ini" {
            return true
        }
        return false
    }

    public static func isImageEntry(_ path: String) -> Bool {
        guard !isJunkPath(path) else { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        return supportedImageExtensions.contains(ext)
    }

    public static func isComicInfoXML(_ path: String) -> Bool {
        guard !isJunkPath(path) else { return false }
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == "comicinfo.xml"
    }

    /// 自然排序：确保 10.jpg 排在 9.jpg 之后 (SPEC §7.3)
    public static func naturalSort(_ paths: [String]) -> [String] {
        paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

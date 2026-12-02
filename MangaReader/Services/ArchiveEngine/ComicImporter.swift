import Foundation
import SwiftData

public struct ImportInspectionResult: Sendable {
    public let sourceURL: URL
    public let detectedFormat: DetectedArchiveFormat
    public let requiresCBRRepackagePrompt: Bool
}

public enum ComicImportError: Error, LocalizedError {
    case unsupportedFormat
    case emptyArchive

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "暂不支持该文件格式，请导入 CBZ / ZIP / CBR / PDF 文件。"
        case .emptyArchive: return "压缩包内未找到可显示的漫画图片。"
        }
    }
}

/// 本地漫画导入协调器：魔数嗅探 -> ComicInfo.xml 解析 -> 写入本地目录与 SwiftData
public enum ComicImporter {
    public static func inspect(url: URL) throws -> ImportInspectionResult {
        let format = try ArchiveEntryFilter.sniffFormat(at: url)
        return ImportInspectionResult(
            sourceURL: url,
            detectedFormat: format,
            requiresCBRRepackagePrompt: format == .rar
        )
    }

    @MainActor
    @discardableResult
    public static func importLocalArchive(
        from sourceURL: URL,
        into context: ModelContext,
        storage: StorageManager = .shared
    ) throws -> ComicSeries {
        let format = try ArchiveEntryFilter.sniffFormat(at: sourceURL)
        guard format != .unknown else {
            throw ComicImportError.unsupportedFormat
        }

        let localURL = try storage.importLocalFile(from: sourceURL)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let fallbackTitle = localURL.deletingPathExtension().lastPathComponent

        var metadata: ComicInfoMetadata?
        var pageCount = 1

        switch format {
        case .zip:
            let reader = try ZipArchiveReader(url: localURL)
            guard reader.pageCount > 0 else { throw ComicImportError.emptyArchive }
            pageCount = reader.pageCount
            if let xmlData = try reader.readComicInfoData() {
                metadata = ComicInfoParser.parse(data: xmlData)
            }
        case .pdf:
            let reader = try PDFArchiveReader(url: localURL)
            guard reader.pageCount > 0 else { throw ComicImportError.emptyArchive }
            pageCount = reader.pageCount
        case .rar, .sevenZip:
            // 非流式格式记录为本地待解压卷
            pageCount = 1
        case .unknown:
            throw ComicImportError.unsupportedFormat
        }

        let seriesTitle = metadata?.series ?? fallbackTitle
        let volumeTitle = metadata?.title ?? fallbackTitle
        let direction = metadata?.inferredReadingDirection ?? .rtl

        let series = ComicSeries(
            title: seriesTitle,
            author: metadata?.writer ?? "本地收藏",
            summary: metadata?.summary ?? "",
            tags: metadata?.genres ?? [],
            sourceType: .local,
            sourceName: "本地导入",
            defaultDirection: direction,
            lastReadAt: Date()
        )
        let volume = ComicVolume(
            title: volumeTitle,
            volumeNumber: metadata?.number ?? 1,
            fileFormat: format.displayFormatTag,
            fileSizeBytes: fileSize,
            localCachePath: localURL.path,
            totalPages: metadata?.pageCount ?? pageCount,
            currentPage: 1,
            isRead: false,
            autoDetectedRTL: metadata?.isAutoDetectedRTL ?? false,
            series: series
        )
        series.volumes.append(volume)
        context.insert(series)
        try context.save()
        return series
    }
}

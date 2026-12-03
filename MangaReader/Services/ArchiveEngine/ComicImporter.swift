import Foundation
import CoreGraphics
import ImageIO
import SwiftData
import UniformTypeIdentifiers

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

/// 本地漫画导入协调器：魔数嗅探 -> ComicInfo.xml 解析 -> 封面缩略图提取 -> 同名系列自动归并 -> 写入 SwiftData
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
        storage: StorageManager = .shared,
        repackageCBRToCBZ: Bool = false
    ) throws -> ComicSeries {
        let format = try ArchiveEntryFilter.sniffFormat(at: sourceURL)
        guard format != .unknown else {
            AppLogger.warning(.archive, "Import rejected unsupported format file=\(sourceURL.lastPathComponent)")
            throw ComicImportError.unsupportedFormat
        }
        AppLogger.info(.archive, "Importing local archive file=\(sourceURL.lastPathComponent) format=\(format)")

        var localURL = try storage.importLocalFile(from: sourceURL)
        var resolvedFormat = format
        var metadata: ComicInfoMetadata?
        var pageCount = 1
        var coverCGImage: CGImage?

        switch format {
        case .zip:
            let reader = try ZipArchiveReader(url: localURL)
            guard reader.pageCount > 0 else { throw ComicImportError.emptyArchive }
            pageCount = reader.pageCount
            if let xmlData = try reader.readComicInfoData() {
                metadata = ComicInfoParser.parse(data: xmlData)
            }
            if let firstPageData = try? reader.readImageData(at: 0) {
                coverCGImage = ImageIODecoder.downsample(data: firstPageData, maxPixelSize: 720)
            }
        case .pdf:
            let reader = try PDFArchiveReader(url: localURL)
            guard reader.pageCount > 0 else { throw ComicImportError.emptyArchive }
            pageCount = reader.pageCount
            coverCGImage = try? reader.renderPage(at: 0, maxPixelSize: 720)
        case .rar:
            let rarReader = try RarArchiveReader(url: localURL)
            guard rarReader.pageCount > 0 else { throw ComicImportError.emptyArchive }
            pageCount = rarReader.pageCount
            if let xmlData = try rarReader.readComicInfoData() {
                metadata = ComicInfoParser.parse(data: xmlData)
            }
            if let firstPageData = try? rarReader.readImageData(at: 0) {
                coverCGImage = ImageIODecoder.downsample(data: firstPageData, maxPixelSize: 720)
            }
            if repackageCBRToCBZ {
                let cbzURL = localURL.deletingPathExtension().appendingPathExtension("cbz")
                try rarReader.repackageToCBZ(destinationURL: cbzURL)
                try? FileManager.default.removeItem(at: localURL)
                localURL = cbzURL
                resolvedFormat = .zip
            }
        case .sevenZip:
            pageCount = 1
        case .unknown:
            throw ComicImportError.unsupportedFormat
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let fallbackTitle = localURL.deletingPathExtension().lastPathComponent

        let seriesTitle = metadata?.series ?? fallbackTitle
        let volumeTitle = metadata?.title ?? fallbackTitle
        let direction = metadata?.inferredReadingDirection ?? .rtl
        let savedCoverPath = coverCGImage.flatMap { saveCoverThumbnail($0, storage: storage) }

        // 若已存在同名系列，自动归并为新分卷
        let descriptor = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.title == seriesTitle })
        let existingSeries = (try? context.fetch(descriptor))?.first

        let targetSeries: ComicSeries
        if let existingSeries {
            targetSeries = existingSeries
            if targetSeries.coverCachePath == nil, let savedCoverPath {
                targetSeries.coverCachePath = savedCoverPath
            }
            targetSeries.lastReadAt = Date()
        } else {
            let newSeries = ComicSeries(
                title: seriesTitle,
                author: metadata?.writer ?? "本地收藏",
                summary: metadata?.summary ?? "",
                tags: metadata?.genres ?? [],
                coverCachePath: savedCoverPath,
                sourceType: .local,
                sourceName: "本地导入",
                defaultDirection: direction,
                lastReadAt: Date()
            )
            context.insert(newSeries)
            targetSeries = newSeries
        }

        let nextVolNum = metadata?.number ?? Double(targetSeries.volumes.count + 1)
        let volume = ComicVolume(
            title: volumeTitle,
            volumeNumber: nextVolNum,
            fileFormat: resolvedFormat.displayFormatTag,
            fileSizeBytes: fileSize,
            localCachePath: localURL.path,
            totalPages: metadata?.pageCount ?? pageCount,
            currentPage: 1,
            isRead: false,
            autoDetectedRTL: metadata?.isAutoDetectedRTL ?? false,
            series: targetSeries
        )
        targetSeries.volumes.append(volume)
        try context.save()
        return targetSeries
    }

    /// 删除作品并同步清理本地归档文件与缩略图
    @MainActor
    public static func deleteSeries(_ series: ComicSeries, from context: ModelContext) {
        let fm = FileManager.default
        for vol in series.volumes {
            if let path = vol.localCachePath, !path.hasPrefix("bundle://"), fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
        }
        if let cover = series.coverCachePath, !cover.hasPrefix("bundle://"), fm.fileExists(atPath: cover) {
            try? fm.removeItem(atPath: cover)
        }
        context.delete(series)
        try? context.save()
    }

    private static func saveCoverThumbnail(_ image: CGImage, storage: StorageManager) -> String? {
        storage.ensureDirectoriesExist()
        let fileURL = storage.thumbnailsDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        guard let dest = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return fileURL.path
    }
}

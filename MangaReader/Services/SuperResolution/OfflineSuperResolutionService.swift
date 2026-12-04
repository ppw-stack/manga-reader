import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

public enum OfflineUpscaleOutputFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case heic
    case jpeg

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .heic: return "HEIC（推荐，省空间）"
        case .jpeg: return "JPEG（通用兼容）"
        }
    }

    public var shortBadge: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        }
    }

    public var fileExtension: String {
        switch self {
        case .heic: return "heic"
        case .jpeg: return "jpg"
        }
    }
}

/// 写入转换后 CBZ 内部的轻量化标记文件（.mangareader_ai_upscaled.json），
/// 用于 O(1) 识别已离线超分的本地卷并跳过阅读器实时推理，跨重装/跨设备持久生效。
public struct OfflineUpscaleMarker: Codable, Sendable, Equatable {
    public static let entryName = ".mangareader_ai_upscaled.json"

    public let version: Int
    public let modelID: String
    public let modelDisplayName: String
    public let strength: AISuperResStrength
    public let preserveScreentone: Bool
    public let outputFormat: OfflineUpscaleOutputFormat
    public let completedAt: Date

    public init(
        version: Int = 1,
        modelID: String,
        modelDisplayName: String,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        outputFormat: OfflineUpscaleOutputFormat,
        completedAt: Date = Date()
    ) {
        self.version = version
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.strength = strength
        self.preserveScreentone = preserveScreentone
        self.outputFormat = outputFormat
        self.completedAt = completedAt
    }
}

public enum OfflineUpscaleFileStatus: Equatable, Sendable {
    case pending
    case converting(donePages: Int, totalPages: Int)
    case completed(marker: OfflineUpscaleMarker, fileSizeBytes: Int64)
    case failed(String)

    public var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    public var isConverting: Bool {
        if case .converting = self { return true }
        return false
    }
}

public struct OfflineUpscaleFileItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileURL: URL
    public let displayTitle: String
    public let fileSizeBytes: Int64
    public var status: OfflineUpscaleFileStatus

    public init(
        fileURL: URL,
        displayTitle: String,
        fileSizeBytes: Int64,
        status: OfflineUpscaleFileStatus
    ) {
        self.id = fileURL.path
        self.fileURL = fileURL
        self.displayTitle = displayTitle
        self.fileSizeBytes = fileSizeBytes
        self.status = status
    }
}

public struct OfflineUpscaleConversionResult: Sendable, Equatable {
    public let outputURL: URL
    public let pageCount: Int
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let marker: OfflineUpscaleMarker
    public let elapsedSeconds: Double
}

public enum OfflineSuperResolutionError: Error, LocalizedError {
    case unsupportedFormat(String)
    case emptyArchive
    case pageDecodeFailed(Int)
    case imageEncodeFailed(Int)
    case verificationMismatch(expected: Int, actual: Int)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let fmt):
            return "暂不支持离线超分该格式（\(fmt)）"
        case .emptyArchive:
            return "归档内未找到可转换的漫画页面"
        case .pageDecodeFailed(let page):
            return "第 \(page) 页图片解码失败"
        case .imageEncodeFailed(let page):
            return "第 \(page) 页编码输出失败"
        case .verificationMismatch(let expected, let actual):
            return "输出校验失败：预期 \(expected) 页，实际 \(actual) 页"
        case .cancelled:
            return "已取消离线超分转换"
        }
    }
}

/// 端侧 AI 超分引擎全量离线转换服务：
/// 支持对所有本地文件（CBZ/ZIP/PDF/CBR/RAR）逐页流式转换、HEIC/JPEG 硬件编码、原子替换原文件与热节流保护。
@Observable
public final class OfflineSuperResolutionService: @unchecked Sendable {
    public static let shared = OfflineSuperResolutionService()

    private static let outputFormatKey = "com.mangareader.ai.offlineOutputFormat"
    private static let qualityKey = "com.mangareader.ai.offlineCompressionQuality"

    public var outputFormat: OfflineUpscaleOutputFormat {
        didSet {
            UserDefaults.standard.set(outputFormat.rawValue, forKey: Self.outputFormatKey)
        }
    }

    public var compressionQuality: Double {
        didSet {
            let clamped = min(max(compressionQuality, 0.70), 0.96)
            if clamped != compressionQuality {
                compressionQuality = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.qualityKey)
        }
    }

    public private(set) var items: [OfflineUpscaleFileItem] = []
    public private(set) var isRunning: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var pauseReason: String?
    public private(set) var currentVolumeIndex: Int = 0
    public private(set) var totalVolumesInBatch: Int = 0
    public private(set) var currentVolumeTitle: String = ""
    public private(set) var currentPageDone: Int = 0
    public private(set) var currentPageTotal: Int = 0
    public private(set) var completedInBatch: Int = 0
    public private(set) var failedInBatch: Int = 0
    public private(set) var statusBanner: String?

    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private let stateLock = NSLock()
    @ObservationIgnored private var pausedFlag = false

    public init() {
        let savedFormat = UserDefaults.standard.string(forKey: Self.outputFormatKey)
            .flatMap(OfflineUpscaleOutputFormat.init(rawValue:)) ?? .heic
        let savedQuality = UserDefaults.standard.object(forKey: Self.qualityKey) as? Double ?? 0.88
        self.outputFormat = savedFormat
        self.compressionQuality = min(max(savedQuality, 0.70), 0.96)
    }

    public var pendingCount: Int {
        items.filter { !$0.status.isCompleted }.count
    }

    public var completedCount: Int {
        items.filter { $0.status.isCompleted }.count
    }

    public var overallProgress: Double {
        guard totalVolumesInBatch > 0 else { return 0 }
        let pageFraction = currentPageTotal > 0 ? Double(currentPageDone) / Double(currentPageTotal) : 0
        let completedBase = Double(max(0, currentVolumeIndex - 1))
        return min(max((completedBase + pageFraction) / Double(totalVolumesInBatch), 0), 1)
    }

    // MARK: - Marker Fast Detection

    /// O(1) 仅通过 ZIP Central Directory 检测归档是否已完成离线全量超分（不解压图片数据）
    public static func readUpscaleMarker(at url: URL) -> OfflineUpscaleMarker? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let reader = try? ZipArchiveReader(url: url),
              let entry = reader.allEntries.first(where: { $0.path == OfflineUpscaleMarker.entryName }),
              let data = try? reader.readEntryData(entry) else {
            return nil
        }
        return try? JSONDecoder().decode(OfflineUpscaleMarker.self, from: data)
    }

    public static func isOfflineUpscaled(at url: URL) -> Bool {
        readUpscaleMarker(at: url) != nil
    }

    // MARK: - Local File Scanning

    @MainActor
    public func refreshLocalFiles(volumes: [ComicVolume]) {
        let files = StorageManager.shared.listLocalComicFiles()
        let existingConverting = Dictionary(
            uniqueKeysWithValues: items.compactMap { item -> (String, OfflineUpscaleFileStatus)? in
                item.status.isConverting ? (item.id, item.status) : nil
            }
        )

        var volumeByName: [String: ComicVolume] = [:]
        for vol in volumes {
            if let path = vol.localCachePath {
                volumeByName[(path as NSString).lastPathComponent] = vol
            }
        }

        var scanned: [OfflineUpscaleFileItem] = []
        for url in files {
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let matched = volumeByName[url.lastPathComponent]
            let title: String
            if let matched {
                if let seriesTitle = matched.series?.title, !seriesTitle.isEmpty {
                    title = "\(seriesTitle) · \(matched.title)"
                } else {
                    title = matched.title
                }
            } else {
                title = url.deletingPathExtension().lastPathComponent
            }

            let status: OfflineUpscaleFileStatus
            if let live = existingConverting[url.path] {
                status = live
            } else if let marker = Self.readUpscaleMarker(at: url) {
                status = .completed(marker: marker, fileSizeBytes: size)
            } else {
                status = .pending
            }

            scanned.append(
                OfflineUpscaleFileItem(
                    fileURL: url,
                    displayTitle: title,
                    fileSizeBytes: size,
                    status: status
                )
            )
        }
        items = scanned
    }

    // MARK: - Batch Controls

    @MainActor
    public func startBatchConversion(
        targetURLs: [URL]? = nil,
        forceReconvert: Bool = false,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        volumes: [ComicVolume],
        modelContext: ModelContext?
    ) {
        guard !isRunning else { return }

        refreshLocalFiles(volumes: volumes)

        let queue: [OfflineUpscaleFileItem]
        if let targetURLs {
            let targetSet = Set(targetURLs.map(\.path))
            queue = items.filter { item in
                targetSet.contains(item.fileURL.path) && (forceReconvert || !item.status.isCompleted)
            }
        } else {
            queue = items.filter { forceReconvert || !$0.status.isCompleted }
        }

        guard !queue.isEmpty else {
            statusBanner = "所有本地文件均已完成离线超分，无需重复转换。"
            return
        }

        isRunning = true
        isPaused = false
        pauseReason = nil
        setPausedFlag(false)
        totalVolumesInBatch = queue.count
        currentVolumeIndex = 0
        currentPageDone = 0
        currentPageTotal = 0
        completedInBatch = 0
        failedInBatch = 0
        statusBanner = nil

        let chosenFormat = outputFormat
        let chosenQuality = compressionQuality
        let activeModelID = ModelDownloadManager.shared.activeModelID ?? "CoreImage-Builtin"
        let activeModelName = ModelDownloadManager.shared.activeModelDisplayName

        setIdleTimerDisabled(true)
        AppLogger.info(
            .ai,
            "offline batch start count=\(queue.count) model=\(activeModelID) format=\(chosenFormat.rawValue) quality=\(String(format: "%.2f", chosenQuality)) strength=\(strength.rawValue) screentone=\(preserveScreentone)"
        )

        batchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.isRunning = false
                    self.isPaused = false
                    self.pauseReason = nil
                    self.setPausedFlag(false)
                    self.setIdleTimerDisabled(false)
                    self.batchTask = nil
                }
            }

            for (idx, item) in queue.enumerated() {
                if Task.isCancelled { break }
                await self.waitIfPaused()
                if Task.isCancelled { break }

                await MainActor.run {
                    self.currentVolumeIndex = idx + 1
                    self.currentVolumeTitle = item.displayTitle
                    self.currentPageDone = 0
                    self.currentPageTotal = 0
                    self.updateItemStatus(path: item.fileURL.path, status: .converting(donePages: 0, totalPages: 0))
                }

                do {
                    let useAutoRoutingMeta = ModelDownloadManager.shared.isDualModelAutoRoutingActive
                    let result = try await self.convertSingleFile(
                        at: item.fileURL,
                        strength: strength,
                        preserveScreentone: preserveScreentone,
                        outputFormat: chosenFormat,
                        compressionQuality: chosenQuality,
                        modelID: useAutoRoutingMeta ? nil : activeModelID,
                        modelDisplayName: useAutoRoutingMeta ? nil : activeModelName,
                        onProgress: { [weak self] done, total in
                            Task { @MainActor in
                                guard let self else { return }
                                self.currentPageDone = done
                                self.currentPageTotal = total
                                self.updateItemStatus(
                                    path: item.fileURL.path,
                                    status: .converting(donePages: done, totalPages: total)
                                )
                            }
                        }
                    )

                    await MainActor.run {
                        self.reconcileConvertedVolume(
                            oldURL: item.fileURL,
                            result: result,
                            volumes: volumes,
                            modelContext: modelContext
                        )
                        self.completedInBatch += 1
                        self.refreshLocalFiles(volumes: volumes)
                    }
                } catch is CancellationError {
                    break
                } catch OfflineSuperResolutionError.cancelled {
                    break
                } catch {
                    AppLogger.error(.ai, "offline convert failed file=\(item.fileURL.lastPathComponent)", error: error)
                    await MainActor.run {
                        self.failedInBatch += 1
                        self.updateItemStatus(path: item.fileURL.path, status: .failed(error.localizedDescription))
                    }
                }
            }

            let wasCancelled = Task.isCancelled
            await MainActor.run {
                self.refreshLocalFiles(volumes: volumes)
                if wasCancelled {
                    self.statusBanner = "已取消离线转换（已完成 \(self.completedInBatch) / \(self.totalVolumesInBatch) 卷，未完成卷原文件未改动）。"
                } else if self.failedInBatch > 0 {
                    self.statusBanner = "批量转换结束：成功 \(self.completedInBatch) 卷，失败 \(self.failedInBatch) 卷。"
                } else {
                    self.statusBanner = "全部完成：已成功离线超分 \(self.completedInBatch) 卷，阅读时将自动跳过实时计算。"
                }
                AppLogger.info(
                    .ai,
                    "offline batch finish cancelled=\(wasCancelled) completed=\(self.completedInBatch) failed=\(self.failedInBatch)"
                )
            }
        }
    }

    @MainActor
    public func pause(reason: String? = nil) {
        guard isRunning else { return }
        isPaused = true
        pauseReason = reason ?? "已手动暂停"
        setPausedFlag(true)
        setIdleTimerDisabled(false)
    }

    @MainActor
    public func resume() {
        guard isRunning, isPaused else { return }
        isPaused = false
        pauseReason = nil
        setPausedFlag(false)
        setIdleTimerDisabled(true)
    }

    @MainActor
    public func cancel() {
        batchTask?.cancel()
        setPausedFlag(false)
        isPaused = false
        pauseReason = nil
        setIdleTimerDisabled(false)
    }

    // MARK: - Single File Core Pipeline (Testable & Atomic)

    /// 对单个本地文件执行离线全量超分并原子替换原文件（临时文件落盘校验通过后才替换，取消/失败零破坏）
    public func convertSingleFile(
        at sourceURL: URL,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        outputFormat: OfflineUpscaleOutputFormat? = nil,
        compressionQuality: Double? = nil,
        modelID: String? = nil,
        modelDisplayName: String? = nil,
        tempDirectory: URL? = nil,
        pipeline: SuperResolutionPipeline = .shared,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> OfflineUpscaleConversionResult {
        let startedAt = Date()
        let fm = FileManager.default
        let beforeBytes = Int64((try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let format = try ArchiveEntryFilter.sniffFormat(at: sourceURL)

        let targetFormat = outputFormat ?? self.outputFormat
        let quality = compressionQuality ?? self.compressionQuality
        let resolvedModelID = modelID ?? ModelDownloadManager.shared.activeModelID ?? "CoreImage-Builtin"
        let resolvedModelName = modelDisplayName ?? ModelDownloadManager.shared.activeModelDisplayName

        let workDir = tempDirectory ?? StorageManager.shared.tempCacheDirectory
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let tempOutputURL = workDir.appendingPathComponent("offline_sr_\(UUID().uuidString).cbz.part")
        defer {
            if fm.fileExists(atPath: tempOutputURL.path) {
                try? fm.removeItem(at: tempOutputURL)
            }
        }

        let writer = try StreamingZipArchiveWriter(destinationURL: tempOutputURL)
        let pageCount: Int
        var effectiveFormat = targetFormat
        var bwPagesCount = 0
        var colorPagesCount = 0

        switch format {
        case .zip:
            let reader = try ZipArchiveReader(url: sourceURL)
            pageCount = reader.pageCount
            guard pageCount > 0 else { throw OfflineSuperResolutionError.emptyArchive }
            if let comicInfo = try? reader.readComicInfoData() {
                try writer.appendEntry(name: "ComicInfo.xml", data: comicInfo)
            }
            onProgress?(0, pageCount)
            for idx in 0..<pageCount {
                try await checkCancellationAndThermalGuard()
                let encoded = try await processPage(
                    pageNumber: idx + 1,
                    decode: {
                        let raw = try reader.readImageData(at: idx)
                        return ImageIODecoder.downsample(data: raw, maxPixelSize: 2400)
                    },
                    strength: strength,
                    preserveScreentone: preserveScreentone,
                    preferredFormat: targetFormat,
                    quality: quality,
                    pipeline: pipeline
                )
                effectiveFormat = encoded.actualFormat
                if encoded.colorType == .color { colorPagesCount += 1 } else { bwPagesCount += 1 }
                let name = String(format: "page_%04d.%@", idx + 1, encoded.actualFormat.fileExtension)
                try writer.appendEntry(name: name, data: encoded.data)
                onProgress?(idx + 1, pageCount)
            }

        case .pdf:
            let reader = try PDFArchiveReader(url: sourceURL)
            pageCount = reader.pageCount
            guard pageCount > 0 else { throw OfflineSuperResolutionError.emptyArchive }
            onProgress?(0, pageCount)
            for idx in 0..<pageCount {
                try await checkCancellationAndThermalGuard()
                let encoded = try await processPage(
                    pageNumber: idx + 1,
                    decode: {
                        try reader.renderPage(at: idx, maxPixelSize: 1800)
                    },
                    strength: strength,
                    preserveScreentone: preserveScreentone,
                    preferredFormat: targetFormat,
                    quality: quality,
                    pipeline: pipeline
                )
                effectiveFormat = encoded.actualFormat
                if encoded.colorType == .color { colorPagesCount += 1 } else { bwPagesCount += 1 }
                let name = String(format: "page_%04d.%@", idx + 1, encoded.actualFormat.fileExtension)
                try writer.appendEntry(name: name, data: encoded.data)
                onProgress?(idx + 1, pageCount)
            }

        case .rar:
            let reader = try RarArchiveReader(url: sourceURL)
            pageCount = reader.pageCount
            guard pageCount > 0 else { throw OfflineSuperResolutionError.emptyArchive }
            if let comicInfo = try? reader.readComicInfoData() {
                try writer.appendEntry(name: "ComicInfo.xml", data: comicInfo)
            }
            onProgress?(0, pageCount)
            for idx in 0..<pageCount {
                try await checkCancellationAndThermalGuard()
                let encoded = try await processPage(
                    pageNumber: idx + 1,
                    decode: {
                        let raw = try reader.readImageData(at: idx)
                        return ImageIODecoder.downsample(data: raw, maxPixelSize: 2400)
                    },
                    strength: strength,
                    preserveScreentone: preserveScreentone,
                    preferredFormat: targetFormat,
                    quality: quality,
                    pipeline: pipeline
                )
                effectiveFormat = encoded.actualFormat
                if encoded.colorType == .color { colorPagesCount += 1 } else { bwPagesCount += 1 }
                let name = String(format: "page_%04d.%@", idx + 1, encoded.actualFormat.fileExtension)
                try writer.appendEntry(name: name, data: encoded.data)
                onProgress?(idx + 1, pageCount)
            }

        case .sevenZip, .unknown:
            throw OfflineSuperResolutionError.unsupportedFormat(format.displayFormatTag)
        }

        try await checkCancellationAndThermalGuard()

        let isDualRouted = (modelDisplayName == nil) && ModelDownloadManager.shared.isDualModelAutoRoutingActive
        let finalModelDisplayName = isDualRouted
            ? "自动路由 (黑白\(bwPagesCount)/彩\(colorPagesCount))"
            : resolvedModelName
        let marker = OfflineUpscaleMarker(
            modelID: isDualRouted ? "auto-color-routing" : resolvedModelID,
            modelDisplayName: finalModelDisplayName,
            strength: strength,
            preserveScreentone: preserveScreentone,
            outputFormat: effectiveFormat
        )
        let markerData = try JSONEncoder().encode(marker)
        try writer.appendEntry(name: OfflineUpscaleMarker.entryName, data: markerData)
        try writer.finalize()

        // 完整校验生成的 CBZ 页数，确认无损后才执行原子替换
        let verifyReader = try ZipArchiveReader(url: tempOutputURL)
        guard verifyReader.pageCount == pageCount else {
            throw OfflineSuperResolutionError.verificationMismatch(expected: pageCount, actual: verifyReader.pageCount)
        }

        let finalURL: URL
        if format == .zip {
            _ = try fm.replaceItemAt(sourceURL, withItemAt: tempOutputURL)
            finalURL = sourceURL
        } else {
            let cbzURL = sourceURL.deletingPathExtension().appendingPathExtension("cbz")
            if fm.fileExists(atPath: cbzURL.path) {
                _ = try fm.replaceItemAt(cbzURL, withItemAt: tempOutputURL)
            } else {
                try fm.moveItem(at: tempOutputURL, to: cbzURL)
            }
            if cbzURL.path != sourceURL.path {
                try? fm.removeItem(at: sourceURL)
            }
            finalURL = cbzURL
        }

        let afterBytes = Int64((try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let elapsed = Date().timeIntervalSince(startedAt)

        AppLogger.info(
            .ai,
            "offline convert done file=\(finalURL.lastPathComponent) pages=\(pageCount) bwPages=\(bwPagesCount) colorPages=\(colorPagesCount) elapsed=\(String(format: "%.1f", elapsed))s beforeMB=\(String(format: "%.1f", Double(beforeBytes) / 1_048_576)) afterMB=\(String(format: "%.1f", Double(afterBytes) / 1_048_576)) format=\(effectiveFormat.rawValue)"
        )

        return OfflineUpscaleConversionResult(
            outputURL: finalURL,
            pageCount: pageCount,
            beforeBytes: beforeBytes,
            afterBytes: afterBytes,
            marker: marker,
            elapsedSeconds: elapsed
        )
    }

    // MARK: - Internal Helpers

    private struct EncodedPagePayload: Sendable {
        let data: Data
        let actualFormat: OfflineUpscaleOutputFormat
        let colorType: PageColorType
    }

    private func processPage(
        pageNumber: Int,
        decode: @escaping @Sendable () throws -> CGImage?,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        preferredFormat: OfflineUpscaleOutputFormat,
        quality: Double,
        pipeline: SuperResolutionPipeline
    ) async throws -> EncodedPagePayload {
        try await Task.detached(priority: .utility) {
            try autoreleasepool {
                guard let decoded = try decode() else {
                    throw OfflineSuperResolutionError.pageDecodeFailed(pageNumber)
                }
                let colorType = PageColorClassifier.classify(decoded)
                let routedModelID = ModelDownloadManager.shared.resolveModelID(for: colorType)
                let enhanced = pipeline.enhanceSync(
                    image: decoded,
                    strength: strength,
                    preserveScreentone: preserveScreentone,
                    qualityMode: .offlineMaxQuality,
                    preferredModelID: routedModelID
                )
                guard let encoded = Self.encodeCGImage(
                    enhanced,
                    preferredFormat: preferredFormat,
                    quality: quality,
                    colorType: colorType
                ) else {
                    throw OfflineSuperResolutionError.imageEncodeFailed(pageNumber)
                }
                return encoded
            }
        }.value
    }

    private static func encodeCGImage(
        _ image: CGImage,
        preferredFormat: OfflineUpscaleOutputFormat,
        quality: Double,
        colorType: PageColorType
    ) -> EncodedPagePayload? {
        if preferredFormat == .heic,
           let heicData = encodeWithUTType(image, utType: UTType.heic.identifier as CFString, quality: quality) {
            return EncodedPagePayload(data: heicData, actualFormat: .heic, colorType: colorType)
        }
        if let jpegData = encodeWithUTType(image, utType: UTType.jpeg.identifier as CFString, quality: quality) {
            return EncodedPagePayload(data: jpegData, actualFormat: .jpeg, colorType: colorType)
        }
        return nil
    }

    private static func encodeWithUTType(_ image: CGImage, utType: CFString, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, utType, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else {
            return nil
        }
        return data as Data
    }

    private func checkCancellationAndThermalGuard() async throws {
        if Task.isCancelled {
            throw OfflineSuperResolutionError.cancelled
        }

        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .critical {
            AppLogger.warning(.ai, "offline convert auto-paused due to critical thermal state")
            await MainActor.run {
                self.pause(reason: "设备温度过高，已自动暂停冷却，请稍后继续")
            }
        } else if thermal == .serious {
            try? await Task.sleep(for: .milliseconds(400))
        }

        await waitIfPaused()

        if Task.isCancelled {
            throw OfflineSuperResolutionError.cancelled
        }
    }

    private func waitIfPaused() async {
        while isPausedFlag() && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func isPausedFlag() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pausedFlag
    }

    private func setPausedFlag(_ value: Bool) {
        stateLock.lock()
        pausedFlag = value
        stateLock.unlock()
    }

    @MainActor
    private func updateItemStatus(path: String, status: OfflineUpscaleFileStatus) {
        if let idx = items.firstIndex(where: { $0.fileURL.path == path }) {
            items[idx].status = status
        }
    }

    @MainActor
    private func reconcileConvertedVolume(
        oldURL: URL,
        result: OfflineUpscaleConversionResult,
        volumes: [ComicVolume],
        modelContext: ModelContext?
    ) {
        let oldName = oldURL.lastPathComponent
        let newName = result.outputURL.lastPathComponent
        var didMutate = false
        for vol in volumes {
            guard let localPath = vol.localCachePath else { continue }
            let storedName = (localPath as NSString).lastPathComponent
            if localPath == oldURL.path || storedName == oldName || storedName == newName {
                vol.localCachePath = result.outputURL.path
                vol.fileFormat = "CBZ"
                vol.fileSizeBytes = result.afterBytes
                vol.totalPages = result.pageCount
                didMutate = true
            }
        }
        if didMutate {
            try? modelContext?.save()
        }
    }

    @MainActor
    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}

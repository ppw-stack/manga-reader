import Foundation
import CoreGraphics
import ImageIO
import Observation
import SwiftData
import UniformTypeIdentifiers

public struct ScannedRemoteComicFile: Sendable, Equatable {
    public let urlString: String
    public let fileName: String
    public let parentFolderName: String?
    public let fileFormat: String
    public let fileSizeBytes: Int64

    public init(
        urlString: String,
        fileName: String,
        parentFolderName: String?,
        fileFormat: String,
        fileSizeBytes: Int64
    ) {
        self.urlString = urlString
        self.fileName = fileName
        self.parentFolderName = parentFolderName
        self.fileFormat = fileFormat.uppercased()
        self.fileSizeBytes = fileSizeBytes
    }
}

public struct GroupedSeriesDraft: Sendable, Equatable {
    public let seriesTitle: String
    public let files: [ScannedRemoteComicFile]
}

public struct RemoteScanResult: Sendable, Equatable {
    public let discoveredFiles: Int
    public let addedSeries: Int
    public let addedVolumes: Int
}

/// 纯函数目录归并器：子文件夹多卷归并为同一系列，根目录单文件独立成册，支持自然排序 (Plan §3)
public enum RemoteScanGrouping {
    public static let supportedFormats: Set<String> = ["CBZ", "ZIP", "CBR", "RAR", "PDF"]

    public static func isSupportedComicFile(name: String) -> Bool {
        guard !ArchiveEntryFilter.isJunkPath(name) else { return false }
        let ext = (name as NSString).pathExtension.uppercased()
        return supportedFormats.contains(ext)
    }

    public static func group(files: [ScannedRemoteComicFile]) -> [GroupedSeriesDraft] {
        var buckets: [String: [ScannedRemoteComicFile]] = [:]

        for file in files where isSupportedComicFile(name: file.fileName) {
            let key: String
            if let parent = file.parentFolderName?.trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty {
                key = parent
            } else {
                key = (file.fileName as NSString).deletingPathExtension
            }
            buckets[key, default: []].append(file)
        }

        return buckets
            .map { title, items in
                let sorted = items.sorted {
                    $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
                }
                return GroupedSeriesDraft(seriesTitle: title, files: sorted)
            }
            .sorted {
                $0.seriesTitle.localizedStandardCompare($1.seriesTitle) == .orderedAscending
            }
    }
}

/// 远程书库递归扫描与增量入库协调器（支持 SMB / WebDAV / OPDS + 后台异步封面提取）
@Observable
public final class RemoteLibraryScanner: @unchecked Sendable {
    public static let shared = RemoteLibraryScanner()

    public private(set) var isScanning: Bool = false
    public private(set) var statusText: String = ""
    public private(set) var discoveredCount: Int = 0
    public private(set) var lastSummary: String?
    public private(set) var lastError: String?

    private let storage: StorageManager

    public init(storage: StorageManager = .shared) {
        self.storage = storage
    }

    /// 扫描单个远程源的指定目录并增量入库到书架
    @MainActor
    @discardableResult
    public func scanFolder(
        source: RemoteSource,
        folderURL: String,
        context: ModelContext,
        maxDepth: Int = 4
    ) async -> RemoteScanResult {
        isScanning = true
        discoveredCount = 0
        lastError = nil
        statusText = "正在扫描：\(source.name)..."

        let sourceID = source.id
        let sourceName = source.name
        let proto = source.protocolType
        let username = source.username
        let password = KeychainService.shared.loadSecret(forAccount: sourceID.uuidString)

        do {
            if proto == .kavita {
                let result = try await scanKavitaFolder(
                    source: source,
                    folderURL: folderURL,
                    context: context
                )
                source.lastSyncedAt = Date()
                try? context.save()
                lastSummary = "Kavita 同步完成：发现 \(result.discoveredFiles) 话，新增 \(result.addedSeries) 部作品 · \(result.addedVolumes) 卷"
                statusText = ""
                isScanning = false
                scheduleAutoMetadataScrapeIfEnabled(sourceID: sourceID, context: context)
                return result
            }

            let discovered = try await collectFilesRecursively(
                protocolType: proto,
                folderURLString: folderURL,
                parentFolderName: nil,
                depth: 0,
                maxDepth: maxDepth,
                username: username,
                password: password
            )

            let result = upsertIntoBookshelf(
                files: discovered,
                sourceID: sourceID,
                sourceName: sourceName,
                protocolType: proto,
                folderURL: folderURL,
                context: context
            )

            source.lastSyncedAt = Date()
            try? context.save()

            lastSummary = "扫描完成：发现 \(result.discoveredFiles) 个文件，新增 \(result.addedSeries) 部作品 · \(result.addedVolumes) 卷"
            statusText = ""
            isScanning = false

            // 后台低优先级 2 路并发提取封面缩略图与 ComicInfo.xml
            scheduleCoverExtraction(
                sourceID: sourceID,
                protocolType: proto,
                username: username,
                password: password,
                context: context
            )
            scheduleAutoMetadataScrapeIfEnabled(sourceID: sourceID, context: context)

            return result
        } catch {
            AppLogger.error(.remote, "Remote scan failed sourceID=\(sourceID) protocol=\(proto.rawValue)", error: error)
            lastError = error.localizedDescription
            statusText = ""
            isScanning = false
            return RemoteScanResult(discoveredFiles: 0, addedSeries: 0, addedVolumes: 0)
        }
    }

    /// 扫描所有远程源已绑定的书库目录（供书架下拉刷新调用）
    @MainActor
    public func scanAllConfiguredSources(context: ModelContext) async {
        guard let sources = try? context.fetch(FetchDescriptor<RemoteSource>()) else { return }
        let targets: [(RemoteSource, String)] = sources.flatMap { source in
            source.libraryFolders.map { (source, $0) }
        }
        guard !targets.isEmpty else { return }

        var totalSeries = 0
        var totalVolumes = 0
        for (source, folder) in targets {
            let res = await scanFolder(source: source, folderURL: folder, context: context)
            totalSeries += res.addedSeries
            totalVolumes += res.addedVolumes
        }
        lastSummary = totalVolumes > 0
            ? "书库已同步：新增 \(totalSeries) 部作品 · \(totalVolumes) 卷"
            : "书库已是最新"
    }

    /// 将扫描到的文件列表增量写入 SwiftData（严格保留已有卷的阅读进度、书签与本地缓存）
    @MainActor
    public func upsertIntoBookshelf(
        files: [ScannedRemoteComicFile],
        sourceID: UUID,
        sourceName: String,
        protocolType: SourceProtocol,
        folderURL: String,
        context: ModelContext
    ) -> RemoteScanResult {
        let grouped = RemoteScanGrouping.group(files: files)
        let existingSeriesList = (try? context.fetch(FetchDescriptor<ComicSeries>())) ?? []
        let existingVolumesList = (try? context.fetch(FetchDescriptor<ComicVolume>())) ?? []

        var volumesByRemotePath: [String: ComicVolume] = [:]
        for vol in existingVolumesList {
            if let path = vol.remotePath {
                volumesByRemotePath[path] = vol
            }
        }

        var seriesByKey: [String: ComicSeries] = [:]
        for s in existingSeriesList {
            let key = "\(s.remoteSourceID?.uuidString ?? "local")::\(s.title)"
            seriesByKey[key] = s
        }

        var addedSeries = 0
        var addedVolumes = 0

        for draft in grouped {
            let seriesKey = "\(sourceID.uuidString)::\(draft.seriesTitle)"
            let series: ComicSeries
            if let existing = seriesByKey[seriesKey] {
                series = existing
            } else {
                let created = ComicSeries(
                    title: draft.seriesTitle,
                    author: sourceName,
                    summary: "",
                    tags: [],
                    coverCachePath: nil,
                    sourceType: protocolType,
                    sourceName: "\(sourceName) · 流式直读",
                    remoteSourceID: sourceID,
                    remoteFolderURL: folderURL,
                    defaultDirection: .rtl,
                    isOngoing: true
                )
                context.insert(created)
                seriesByKey[seriesKey] = created
                series = created
                addedSeries += 1
            }

            for (idx, file) in draft.files.enumerated() {
                if let existingVol = volumesByRemotePath[file.urlString] {
                    // 已存在：仅更新文件体积，严禁覆盖 currentPage / isRead / bookmarkedPages / localCachePath
                    if file.fileSizeBytes > 0 {
                        existingVol.fileSizeBytes = file.fileSizeBytes
                    }
                    continue
                }

                let displayTitle = (file.fileName as NSString).deletingPathExtension
                let volNum = Self.extractVolumeNumber(from: displayTitle) ?? Double(series.volumes.count + idx + 1)
                let newVol = ComicVolume(
                    title: displayTitle,
                    volumeNumber: volNum,
                    fileFormat: file.fileFormat,
                    fileSizeBytes: file.fileSizeBytes,
                    remotePath: file.urlString,
                    remoteSourceID: sourceID,
                    localCachePath: nil,
                    totalPages: 0,
                    currentPage: 1,
                    isRead: false,
                    series: series
                )
                series.volumes.append(newVol)
                volumesByRemotePath[file.urlString] = newVol
                addedVolumes += 1
            }
        }

        try? context.save()
        return RemoteScanResult(
            discoveredFiles: files.count,
            addedSeries: addedSeries,
            addedVolumes: addedVolumes
        )
    }

    // MARK: - 递归远程目录遍历

    private func collectFilesRecursively(
        protocolType: SourceProtocol,
        folderURLString: String,
        parentFolderName: String?,
        depth: Int,
        maxDepth: Int,
        username: String?,
        password: String?
    ) async throws -> [ScannedRemoteComicFile] {
        guard depth <= maxDepth else { return [] }

        let entries: [RemoteDirectoryItem]
        switch protocolType {
        case .smb:
            entries = try await SMBClient().listDirectory(
                urlString: folderURLString,
                username: username,
                password: password
            )
        case .guangyapan:
            guard let parsed = GuangYaPanURLCodec.parse(folderURLString) else { return [] }
            entries = try await GuangYaPanClient.shared.listDirectory(
                sourceID: parsed.sourceID,
                folderID: parsed.fileID
            )
        case .webdav:
            guard let url = URL(string: folderURLString) else { return [] }
            entries = try await WebDAVClient().listDirectory(url: url, username: username, password: password)
        case .opds:
            guard let url = URL(string: folderURLString) else { return [] }
            let feed = try await OPDSClient().fetchFeed(url: url, username: username, password: password)
            entries = feed.entries.compactMap { entry in
                if let sub = entry.subsectionURL {
                    return RemoteDirectoryItem(href: sub, name: entry.title, isDirectory: true, contentLength: 0)
                }
                if let acq = entry.acquisitionURL ?? entry.pageStreamTemplateURL {
                    return RemoteDirectoryItem(href: acq, name: entry.title, isDirectory: false, contentLength: 0)
                }
                return nil
            }
        default:
            return []
        }

        var collected: [ScannedRemoteComicFile] = []
        let baseURL = URL(string: folderURLString)

        for entry in entries {
            let resolvedURL: String
            if entry.href.lowercased().hasPrefix("smb://")
                || entry.href.lowercased().hasPrefix("guangyapan://")
                || entry.href.lowercased().hasPrefix("http://")
                || entry.href.lowercased().hasPrefix("https://") {
                resolvedURL = entry.href
            } else if let base = baseURL, let abs = URL(string: entry.href, relativeTo: base)?.absoluteURL {
                resolvedURL = abs.absoluteString
            } else {
                resolvedURL = entry.href
            }

            if entry.isDirectory {
                if depth < maxDepth {
                    let subFiles = try await collectFilesRecursively(
                        protocolType: protocolType,
                        folderURLString: resolvedURL,
                        parentFolderName: entry.name,
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        username: username,
                        password: password
                    )
                    collected.append(contentsOf: subFiles)
                }
            } else if RemoteScanGrouping.isSupportedComicFile(name: entry.name) {
                let file = ScannedRemoteComicFile(
                    urlString: resolvedURL,
                    fileName: entry.name,
                    parentFolderName: parentFolderName,
                    fileFormat: entry.fileFormat,
                    fileSizeBytes: entry.contentLength
                )
                collected.append(file)
                let currentTotal = collected.count
                await MainActor.run {
                    self.discoveredCount += 1
                    self.statusText = "正在扫描：已发现 \(self.discoveredCount) 卷..."
                }
                _ = currentTotal
            }
        }

        return collected
    }

    /// 为指定系列中尚未解析页数的所有远端 CBZ/ZIP 卷并发补齐真实页数（每个文件仅拉取末尾 64KB Central Directory）
    @MainActor
    public func indexMissingPageCounts(for series: ComicSeries, context: ModelContext) async {
        guard let sourceID = series.remoteSourceID else { return }
        let srcDesc = FetchDescriptor<RemoteSource>(predicate: #Predicate { $0.id == sourceID })
        guard let source = (try? context.fetch(srcDesc))?.first else { return }
        let proto = source.protocolType
        guard proto == .smb || proto == .webdav || proto == .guangyapan else { return }

        let username = source.username
        let password = KeychainService.shared.loadSecret(forAccount: sourceID.uuidString)

        struct PageCountJob: Sendable {
            let volumeID: UUID
            let remotePath: String
            let fileSizeBytes: Int64
        }

        // 若作品缺少封面，顺带触发后台封面提取自愈
        if series.coverCachePath == nil {
            scheduleCoverExtraction(
                sourceID: sourceID,
                protocolType: proto,
                username: username,
                password: password,
                context: context
            )
        }

        let jobs: [PageCountJob] = series.sortedVolumes.compactMap { vol in
            guard vol.totalPages <= 1,
                  let remotePath = vol.remotePath,
                  vol.fileFormat == "CBZ" || vol.fileFormat == "ZIP" else {
                return nil
            }
            return PageCountJob(volumeID: vol.id, remotePath: remotePath, fileSizeBytes: vol.fileSizeBytes)
        }
        guard !jobs.isEmpty else { return }

        // 每次 2 路并发读取 Central Directory，极轻量
        var idx = 0
        while idx < jobs.count {
            let batch = Array(jobs[idx..<min(idx + 2, jobs.count)])
            idx += 2

            await withTaskGroup(of: (UUID, Int)?.self) { group in
                for job in batch {
                    group.addTask {
                        let count = await Self.fetchRemotePageCount(
                            protocolType: proto,
                            remotePath: job.remotePath,
                            knownFileSize: job.fileSizeBytes > 0 ? job.fileSizeBytes : nil,
                            username: username,
                            password: password
                        )
                        return count.map { (job.volumeID, $0) }
                    }
                }
                for await res in group {
                    guard let (volID, count) = res, count > 0 else { continue }
                    let vDesc = FetchDescriptor<ComicVolume>(predicate: #Predicate { $0.id == volID })
                    if let v = (try? context.fetch(vDesc))?.first {
                        v.totalPages = count
                    }
                }
            }
            try? context.save()
        }
    }

    private static func fetchRemotePageCount(
        protocolType: SourceProtocol,
        remotePath: String,
        knownFileSize: Int64?,
        username: String?,
        password: String?
    ) async -> Int? {
        do {
            switch protocolType {
            case .smb:
                let reader = try await SMBZipArchiveReader.open(
                    urlString: remotePath,
                    username: username,
                    password: password
                )
                return reader.pageCount
            case .webdav:
                guard let url = URL(string: remotePath) else { return nil }
                let auth: String? = (username != nil && password != nil)
                    ? WebDAVClient.makeBasicAuthHeader(username: username!, password: password!)
                    : nil
                let reader = try await RemoteZipArchiveReader.open(url: url, authHeader: auth, knownFileSize: knownFileSize)
                return reader.pageCount
            case .guangyapan:
                guard let parsed = GuangYaPanURLCodec.parse(remotePath) else { return nil }
                let signedURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                    sourceID: parsed.sourceID,
                    fileID: parsed.fileID
                )
                let reader = try await RemoteZipArchiveReader.open(url: signedURL, authHeader: nil, knownFileSize: knownFileSize)
                return reader.pageCount
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    // MARK: - 后台 2 路并发提取封面缩略图与 ComicInfo.xml

    @MainActor
    private func scheduleCoverExtraction(
        sourceID: UUID,
        protocolType: SourceProtocol,
        username: String?,
        password: String?,
        context: ModelContext
    ) {
        guard protocolType == .smb || protocolType == .webdav || protocolType == .guangyapan else { return }
        let descriptor = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.remoteSourceID == sourceID })
        guard let seriesList = try? context.fetch(descriptor) else { return }

        struct CoverJob: Sendable {
            let seriesID: UUID
            let volumeID: UUID
            let remotePath: String
            let fileFormat: String
            let fileSizeBytes: Int64
        }

        let jobs: [CoverJob] = seriesList.compactMap { series in
            guard series.coverCachePath == nil,
                  let firstVol = series.sortedVolumes.first,
                  let remotePath = firstVol.remotePath,
                  firstVol.fileFormat == "CBZ" || firstVol.fileFormat == "ZIP" else {
                return nil
            }
            return CoverJob(
                seriesID: series.id,
                volumeID: firstVol.id,
                remotePath: remotePath,
                fileFormat: firstVol.fileFormat,
                fileSizeBytes: firstVol.fileSizeBytes
            )
        }

        guard !jobs.isEmpty else { return }
        let storage = self.storage

        Task.detached(priority: .utility) {
            // 最多 2 路并发，避免压垮 NAS 连接数
            var index = 0
            while index < jobs.count {
                let batch = Array(jobs[index..<min(index + 2, jobs.count)])
                index += 2

                await withTaskGroup(of: (UUID, UUID, String?, Int?, ComicInfoMetadata?)?.self) { group in
                    for job in batch {
                        group.addTask {
                            await Self.extractRemoteCoverAndMetadata(
                                protocolType: protocolType,
                                remotePath: job.remotePath,
                                knownFileSize: job.fileSizeBytes > 0 ? job.fileSizeBytes : nil,
                                username: username,
                                password: password,
                                storage: storage
                            ).map { (job.seriesID, job.volumeID, $0.coverPath, $0.pageCount, $0.metadata) }
                        }
                    }

                    for await result in group {
                        guard let (seriesID, volumeID, coverPath, pageCount, meta) = result else { continue }
                        await MainActor.run {
                            let sDesc = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.id == seriesID })
                            if let s = (try? context.fetch(sDesc))?.first {
                                if let coverPath { s.coverCachePath = coverPath }
                                if let meta {
                                    if let writer = meta.writer, !writer.isEmpty { s.author = writer }
                                    if let summary = meta.summary, !summary.isEmpty { s.summary = summary }
                                    if !meta.genres.isEmpty { s.tags = meta.genres }
                                    s.defaultDirection = meta.inferredReadingDirection
                                }
                            }
                            let vDesc = FetchDescriptor<ComicVolume>(predicate: #Predicate { $0.id == volumeID })
                            if let v = (try? context.fetch(vDesc))?.first, let pageCount, pageCount > 0 {
                                v.totalPages = pageCount
                                if let meta { v.autoDetectedRTL = meta.isAutoDetectedRTL }
                            }
                            try? context.save()
                        }
                    }
                }
            }
        }
    }

    private struct ExtractedRemoteMeta: Sendable {
        let coverPath: String?
        let pageCount: Int?
        let metadata: ComicInfoMetadata?
    }

    private static func extractRemoteCoverAndMetadata(
        protocolType: SourceProtocol,
        remotePath: String,
        knownFileSize: Int64?,
        username: String?,
        password: String?,
        storage: StorageManager
    ) async -> ExtractedRemoteMeta? {
        do {
            var firstPageData: Data?
            var xmlData: Data?
            var pageCount: Int = 0

            switch protocolType {
            case .smb:
                let reader = try await SMBZipArchiveReader.open(
                    urlString: remotePath,
                    username: username,
                    password: password
                )
                pageCount = reader.pageCount
                if reader.pageCount > 0 {
                    firstPageData = try? await reader.readImageData(at: 0)
                }
                if let infoEntry = reader.comicInfoEntry {
                    xmlData = try? await reader.readEntryData(infoEntry)
                }
            case .webdav:
                guard let url = URL(string: remotePath) else { return nil }
                let auth: String? = (username != nil && password != nil)
                    ? WebDAVClient.makeBasicAuthHeader(username: username!, password: password!)
                    : nil
                let reader = try await RemoteZipArchiveReader.open(url: url, authHeader: auth, knownFileSize: knownFileSize)
                pageCount = reader.pageCount
                if reader.pageCount > 0 {
                    firstPageData = try? await reader.readImageData(at: 0)
                }
                xmlData = try? await reader.readComicInfoData()
            case .guangyapan:
                guard let parsed = GuangYaPanURLCodec.parse(remotePath) else { return nil }
                let signedURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                    sourceID: parsed.sourceID,
                    fileID: parsed.fileID
                )
                let reader = try await RemoteZipArchiveReader.open(url: signedURL, authHeader: nil, knownFileSize: knownFileSize)
                pageCount = reader.pageCount
                if reader.pageCount > 0 {
                    firstPageData = try? await reader.readImageData(at: 0)
                }
                xmlData = try? await reader.readComicInfoData()
            default:
                return nil
            }

            var savedCover: String?
            if let data = firstPageData,
               let cg = ImageIODecoder.downsample(data: data, maxPixelSize: 600) {
                savedCover = saveThumbnail(cg, storage: storage)
            }
            let meta = xmlData.flatMap { ComicInfoParser.parse(data: $0) }
            return ExtractedRemoteMeta(coverPath: savedCover, pageCount: pageCount, metadata: meta)
        } catch {
            return nil
        }
    }

    private static func saveThumbnail(_ image: CGImage, storage: StorageManager) -> String? {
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
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.80]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return fileURL.path
    }

    private static func extractVolumeNumber(from title: String) -> Double? {
        // 提取卷号，如 "Vol.04", "第12卷", "03"
        let pattern = #"(?:vol\.?|v|第)\s*(\d+(?:\.\d+)?)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let range = Range(match.range(at: 1), in: title) {
            return Double(title[range])
        }
        return nil
    }

    /// Kavita 原生结构化同步：直接拉取系列、卷话、元数据、准确页数、进度与真实封面
    @MainActor
    private func scanKavitaFolder(
        source: RemoteSource,
        folderURL: String,
        context: ModelContext
    ) async throws -> RemoteScanResult {
        guard let route = KavitaURLCodec.parse(folderURL) else {
            throw KavitaError.invalidServerURL(folderURL)
        }
        let sourceID = source.id
        let sourceName = source.name

        var targetSeries: [KavitaSeriesDTO] = []
        switch route {
        case .libraries:
            let libs = try await KavitaClient.shared.fetchLibraries(sourceID: sourceID)
            for lib in libs {
                statusText = "正在拉取 Kavita 书库：\(lib.name)..."
                let list = try await KavitaClient.shared.fetchSeries(sourceID: sourceID, libraryId: lib.id)
                targetSeries.append(contentsOf: list)
            }
        case .library(_, let libraryId):
            statusText = "正在拉取 Kavita 系列列表..."
            targetSeries = try await KavitaClient.shared.fetchSeries(sourceID: sourceID, libraryId: libraryId)
        case .series(_, _, let seriesId):
            statusText = "正在拉取 Kavita 系列详情..."
            let detail = try await KavitaClient.shared.fetchSeriesDetail(sourceID: sourceID, seriesId: seriesId)
            targetSeries = [detail]
        case .chapter:
            return RemoteScanResult(discoveredFiles: 0, addedSeries: 0, addedVolumes: 0)
        }

        let existingSeriesList = (try? context.fetch(FetchDescriptor<ComicSeries>())) ?? []
        let existingVolumesList = (try? context.fetch(FetchDescriptor<ComicVolume>())) ?? []

        var seriesByKey: [String: ComicSeries] = [:]
        for s in existingSeriesList where s.remoteSourceID == sourceID {
            seriesByKey[s.title] = s
        }
        var volumesByRemotePath: [String: ComicVolume] = [:]
        for vol in existingVolumesList {
            if let path = vol.remotePath {
                volumesByRemotePath[path] = vol
            }
        }

        var discoveredChapters = 0
        var addedSeries = 0
        var addedVolumes = 0
        let storageRef = self.storage

        for kavitaSeries in targetSeries {
            statusText = "正在同步：\(kavitaSeries.name)..."
            let volumes = (try? await KavitaClient.shared.fetchVolumes(sourceID: sourceID, seriesId: kavitaSeries.id)) ?? []
            let meta = try? await KavitaClient.shared.fetchSeriesMetadata(sourceID: sourceID, seriesId: kavitaSeries.id)

            let chapterFallbackSummary = volumes
                .flatMap { $0.chapters ?? [] }
                .compactMap { $0.summary?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""

            let authorName = meta?.resolvedAuthor ?? "Kavita"
            let summaryText = (meta?.cleanedSummary.isEmpty == false) ? (meta?.cleanedSummary ?? "") : chapterFallbackSummary
            let tagList = meta?.resolvedTags ?? []
            let isOngoing = meta?.isOngoingStatus ?? true

            let seriesModel: ComicSeries
            if let existing = seriesByKey[kavitaSeries.name] {
                seriesModel = existing
                if !summaryText.isEmpty { seriesModel.summary = summaryText }
                if authorName != "Kavita" { seriesModel.author = authorName }
                if !tagList.isEmpty { seriesModel.tags = tagList }
                if let status = meta?.isOngoingStatus { seriesModel.isOngoing = status }
                if seriesModel.remoteFolderURL == nil { seriesModel.remoteFolderURL = folderURL }
            } else {
                seriesModel = ComicSeries(
                    title: kavitaSeries.name,
                    author: authorName,
                    summary: summaryText,
                    tags: tagList,
                    sourceType: .kavita,
                    sourceName: "\(sourceName) · Kavita",
                    remoteSourceID: sourceID,
                    remoteFolderURL: folderURL,
                    isOngoing: isOngoing
                )
                context.insert(seriesModel)
                seriesByKey[kavitaSeries.name] = seriesModel
                addedSeries += 1
            }

            // 拉取并缓存系列真实封面
            let needsCover = seriesModel.coverCachePath.map { !FileManager.default.fileExists(atPath: $0) } ?? true
            if needsCover,
               let coverData = try? await KavitaClient.shared.fetchSeriesCoverData(sourceID: sourceID, seriesId: kavitaSeries.id),
               let cg = ImageIODecoder.downsample(data: coverData, maxPixelSize: 600),
               let savedPath = Self.saveThumbnail(cg, storage: storageRef) {
                seriesModel.coverCachePath = savedPath
            }

            var chapterSeq = 1.0
            for kavitaVol in volumes {
                let chapters = kavitaVol.sortedChapters
                for chapter in chapters {
                    discoveredChapters += 1
                    discoveredCount = discoveredChapters
                    let totalPages = max(1, chapter.pages ?? kavitaVol.pages ?? 1)
                    let remoteLocalPage = KavitaProgressMapper.toLocalPage(
                        kavitaPageNum: chapter.pagesRead ?? 0,
                        totalPages: totalPages
                    )
                    let remotePath = KavitaURLCodec.makeURL(
                        .chapter(
                            sourceID: sourceID,
                            libraryId: kavitaSeries.libraryId,
                            seriesId: kavitaSeries.id,
                            volumeId: kavitaVol.id,
                            chapterId: chapter.id,
                            pages: totalPages
                        )
                    )
                    let title: String
                    if chapters.count == 1,
                       let volName = kavitaVol.name,
                       !volName.isEmpty,
                       volName != "0",
                       kavitaVol.validVolumeNumber != nil {
                        title = volName
                    } else {
                        title = chapter.displayTitle
                    }
                    let resolvedVolNum = chapter.validChapterNumber ?? kavitaVol.validVolumeNumber ?? chapterSeq

                    if let existingVol = volumesByRemotePath[remotePath] {
                        existingVol.title = title
                        existingVol.volumeNumber = resolvedVolNum
                        existingVol.totalPages = totalPages
                        existingVol.currentPage = min(max(existingVol.currentPage, remoteLocalPage), totalPages)
                    } else {
                        let newVol = ComicVolume(
                            title: title,
                            volumeNumber: resolvedVolNum,
                            fileFormat: "KAVITA",
                            fileSizeBytes: 0,
                            remotePath: remotePath,
                            remoteSourceID: sourceID,
                            totalPages: totalPages,
                            currentPage: remoteLocalPage,
                            series: seriesModel
                        )
                        context.insert(newVol)
                        seriesModel.volumes.append(newVol)
                        volumesByRemotePath[remotePath] = newVol
                        addedVolumes += 1
                    }
                    chapterSeq += 1
                }
            }
        }

        try? context.save()
        return RemoteScanResult(
            discoveredFiles: discoveredChapters,
            addedSeries: addedSeries,
            addedVolumes: addedVolumes
        )
    }

    /// 后台低频自动补全缺失外部元数据（Bangumi / AniList，限速 ≤ 2 req/s）
    @MainActor
    private func scheduleAutoMetadataScrapeIfEnabled(sourceID: UUID, context: ModelContext) {
        let enabled = UserDefaults.standard.object(forKey: ReaderSettings.autoScrapeDefaultsKey) as? Bool ?? true
        guard enabled else { return }

        let allSeries = (try? context.fetch(FetchDescriptor<ComicSeries>())) ?? []
        let targets = allSeries.filter { s in
            s.remoteSourceID == sourceID &&
            (s.summary.isEmpty || s.author.isEmpty || s.author == "未知作者" || s.author == "Kavita")
        }
        guard !targets.isEmpty else { return }

        let storageRef = self.storage
        Task { @MainActor in
            for series in targets.prefix(30) {
                _ = await MetadataScraperService.shared.autoScrapeIfMissing(
                    series: series,
                    context: context,
                    storage: storageRef
                )
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }
}

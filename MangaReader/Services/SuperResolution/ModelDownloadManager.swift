import Foundation
import CoreML
import Observation

public enum AIModelMirror: String, CaseIterable, Sendable, Identifiable {
    case hfMirror = "hf-mirror"
    case huggingFace = "huggingface"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hfMirror: return "国内镜像"
        case .huggingFace: return "官方源"
        }
    }

    public var baseHost: String {
        switch self {
        case .hfMirror: return "https://hf-mirror.com"
        case .huggingFace: return "https://huggingface.co"
        }
    }
}

public struct AIModelPreset: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let badge: String
    public let subtitle: String
    public let repoPath: String
    public let fileName: String
    public let expectedSizeBytes: Int64

    public init(
        id: String,
        displayName: String,
        badge: String,
        subtitle: String,
        repoPath: String,
        fileName: String,
        expectedSizeBytes: Int64
    ) {
        self.id = id
        self.displayName = displayName
        self.badge = badge
        self.subtitle = subtitle
        self.repoPath = repoPath
        self.fileName = fileName
        self.expectedSizeBytes = expectedSizeBytes
    }

    public func downloadURL(mirror: AIModelMirror) -> URL? {
        URL(string: "\(mirror.baseHost)/\(repoPath)/resolve/main/\(fileName)")
    }

    public var formattedSize: String {
        StorageBreakdown.format(expectedSizeBytes)
    }

    /// 实测可用的开源 Core ML 漫画/图像超分模型库（BSD-3-Clause）
    public static let catalog: [AIModelPreset] = [
        AIModelPreset(
            id: "ESRGAN-MangaJPEGLQ",
            displayName: "Manga JPEG 去噪超分",
            badge: "漫画推荐",
            subtitle: "专为漫画低清 JPEG 扫图与网点噪点优化（Real-ESRGAN）",
            repoPath: "VincentGOURBIN/RealESRGAN-CoreML",
            fileName: "ESRGAN-MangaJPEGLQ.mlpackage.zip",
            expectedSizeBytes: 9_309_339
        ),
        AIModelPreset(
            id: "RealESRGAN-x4v3-denoise",
            displayName: "RealESRGAN x4v3 极速版",
            badge: "极速轻量",
            subtitle: "超轻量 SRVGGNet 架构，推理最快、发热最低",
            repoPath: "VincentGOURBIN/RealESRGAN-CoreML",
            fileName: "RealESRGAN-x4v3-denoise.mlpackage.zip",
            expectedSizeBytes: 2_286_246
        ),
        AIModelPreset(
            id: "RealESRGAN-UltraSharp",
            displayName: "RealESRGAN UltraSharp",
            badge: "高锐度",
            subtitle: "高细节锐化增强，适合高清彩页与老旧扫描件",
            repoPath: "VincentGOURBIN/RealESRGAN-CoreML",
            fileName: "RealESRGAN-UltraSharp.mlpackage.zip",
            expectedSizeBytes: 30_938_784
        )
    ]
}

public enum AIModelDownloadStage: Equatable, Sendable {
    case downloading(progress: Double)
    case compiling
}

public enum AIModelStatus: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double)
    case installed(sizeBytes: Int64)
    case failed(String)

    public var badgeText: String {
        switch self {
        case .notInstalled: return "内置轻量增强"
        case .downloading(let p): return "下载中 \(Int((p * 100).rounded()))%"
        case .installed(let bytes): return "Core ML · \(StorageBreakdown.format(bytes))"
        case .failed: return "加载失败"
        }
    }
}

public enum ModelDownloadError: Error, LocalizedError {
    case invalidURL
    case httpError(Int)
    case missingModelPackageInArchive

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "模型下载地址无效"
        case .httpError(let code):
            return "模型下载失败 (HTTP \(code))，可尝试切换下载节点"
        case .missingModelPackageInArchive:
            return "压缩包内未找到 .mlpackage 或 .mlmodel 文件"
        }
    }
}

/// 端侧 Core ML 模型按需管理器（支持内置模型库在线下载、自动解压、端侧编译与多模型切换）
@Observable
public final class ModelDownloadManager: @unchecked Sendable {
    public static let shared = ModelDownloadManager()

    private static let activeModelDefaultsKey = "com.mangareader.ai.activeModelID"
    private static let mirrorDefaultsKey = "com.mangareader.ai.downloadMirror"
    private static let legacyModelID = "RealCUGAN"

    public let modelsDirectory: URL
    public private(set) var status: AIModelStatus = .notInstalled
    public private(set) var installedModelIDs: Set<String> = []
    public private(set) var activeModelID: String?
    public private(set) var downloadStages: [String: AIModelDownloadStage] = [:]

    public var selectedMirror: AIModelMirror {
        didSet {
            UserDefaults.standard.set(selectedMirror.rawValue, forKey: Self.mirrorDefaultsKey)
        }
    }

    @ObservationIgnored private var activeTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var activeDownloadTasks: [String: URLSessionDownloadTask] = [:]

    public init(rootDirectory: URL? = nil) {
        let base = rootDirectory ?? StorageManager.shared.rootDirectory
        self.modelsDirectory = base.appendingPathComponent("Models", isDirectory: true)
        self.selectedMirror = UserDefaults.standard.string(forKey: Self.mirrorDefaultsKey)
            .flatMap(AIModelMirror.init(rawValue:)) ?? .hfMirror
        self.activeModelID = UserDefaults.standard.string(forKey: Self.activeModelDefaultsKey)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        refreshStatus()
    }

    public func compiledModelURL(for modelID: String) -> URL {
        modelsDirectory.appendingPathComponent("\(modelID).mlmodelc", isDirectory: true)
    }

    public var compiledModelURL: URL {
        if let id = activeModelID {
            let candidate = compiledModelURL(for: id)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        if let first = installedModelIDs.sorted().first {
            return compiledModelURL(for: first)
        }
        return compiledModelURL(for: Self.legacyModelID)
    }

    public var isModelInstalled: Bool {
        !installedModelIDs.isEmpty
    }

    public var activeModelDisplayName: String {
        guard let id = activeModelID, installedModelIDs.contains(id) else {
            return "内置轻量增强"
        }
        if let preset = AIModelPreset.catalog.first(where: { $0.id == id }) {
            return preset.displayName
        }
        return id
    }

    public func installedSizeBytes(for modelID: String) -> Int64 {
        let url = compiledModelURL(for: modelID)
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        return directorySize(at: url)
    }

    public func refreshStatus() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: nil)) ?? []
        let ids = Set(
            items
                .filter { $0.pathExtension.lowercased() == "mlmodelc" }
                .map { $0.deletingPathExtension().lastPathComponent }
        )
        installedModelIDs = ids

        if let current = activeModelID, ids.contains(current) {
            let size = directorySize(at: compiledModelURL(for: current))
            status = .installed(sizeBytes: size)
        } else if let fallback = ids.sorted().first {
            activeModelID = fallback
            UserDefaults.standard.set(fallback, forKey: Self.activeModelDefaultsKey)
            let size = directorySize(at: compiledModelURL(for: fallback))
            status = .installed(sizeBytes: size)
        } else {
            activeModelID = nil
            UserDefaults.standard.removeObject(forKey: Self.activeModelDefaultsKey)
            status = .notInstalled
        }
    }

    public func selectActiveModel(id: String) {
        guard installedModelIDs.contains(id) else { return }
        activeModelID = id
        UserDefaults.standard.set(id, forKey: Self.activeModelDefaultsKey)
        refreshStatus()
        SuperResolutionPipeline.shared.reloadModel()
    }

    /// 在线下载预设模型（.mlpackage.zip），自动解压并在端侧编译安装
    @MainActor
    public func downloadAndInstall(
        preset: AIModelPreset,
        onComplete: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        guard downloadStages[preset.id] == nil else { return }
        let mirror = selectedMirror
        guard let url = preset.downloadURL(mirror: mirror) else {
            onComplete?(.failure(ModelDownloadError.invalidURL))
            return
        }

        downloadStages[preset.id] = .downloading(progress: 0.01)
        status = .downloading(progress: 0.01)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let downloadedZipURL = try await self.performDownload(url: url, modelID: preset.id)
                defer { try? FileManager.default.removeItem(at: downloadedZipURL) }

                await MainActor.run {
                    self.downloadStages[preset.id] = .compiling
                }

                let tempExtractDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ai_model_\(preset.id)_\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempExtractDir) }

                try Self.extractZipArchive(at: downloadedZipURL, to: tempExtractDir)
                guard let modelSourceURL = Self.locateModelArtifact(in: tempExtractDir) else {
                    throw ModelDownloadError.missingModelPackageInArchive
                }

                try await self.installModel(from: modelSourceURL, modelID: preset.id)

                await MainActor.run {
                    self.downloadStages.removeValue(forKey: preset.id)
                    self.activeTasks.removeValue(forKey: preset.id)
                    self.activeDownloadTasks.removeValue(forKey: preset.id)
                    onComplete?(.success(()))
                }
            } catch {
                if (error as NSError).code != NSURLErrorCancelled {
                    AppLogger.error(.ai, "Model download/install failed modelID=\(preset.id)", error: error)
                }
                await MainActor.run {
                    self.downloadStages.removeValue(forKey: preset.id)
                    self.activeTasks.removeValue(forKey: preset.id)
                    self.activeDownloadTasks.removeValue(forKey: preset.id)
                    self.refreshStatus()
                    if (error as NSError).code != NSURLErrorCancelled {
                        onComplete?(.failure(error))
                    }
                }
            }
        }
        activeTasks[preset.id] = task
    }

    public func cancelDownload(modelID: String) {
        activeDownloadTasks[modelID]?.cancel()
        activeDownloadTasks.removeValue(forKey: modelID)
        activeTasks[modelID]?.cancel()
        activeTasks.removeValue(forKey: modelID)
        downloadStages.removeValue(forKey: modelID)
        refreshStatus()
    }

    /// 导入本地 .mlmodel / .mlpackage / .mlmodelc / .zip 并在端侧编译落盘
    public func installModel(from sourceURL: URL, modelID: String? = nil) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.lowercased()
        let resolvedID = modelID ?? {
            let base = sourceURL.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: ".mlpackage", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return base.isEmpty ? Self.legacyModelID : base
        }()

        let targetURL = compiledModelURL(for: resolvedID)

        if ext == "zip" {
            let tempExtractDir = fm.temporaryDirectory
                .appendingPathComponent("ai_import_\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tempExtractDir) }
            try Self.extractZipArchive(at: sourceURL, to: tempExtractDir)
            guard let artifact = Self.locateModelArtifact(in: tempExtractDir) else {
                throw ModelDownloadError.missingModelPackageInArchive
            }
            try await installModel(from: artifact, modelID: resolvedID)
            return
        }

        let finalCompiledURL: URL
        if ext == "mlmodelc" {
            finalCompiledURL = sourceURL
        } else {
            finalCompiledURL = try await MLModel.compileModel(at: sourceURL)
        }

        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.copyItem(at: finalCompiledURL, to: targetURL)

        await MainActor.run {
            activeModelID = resolvedID
            UserDefaults.standard.set(resolvedID, forKey: Self.activeModelDefaultsKey)
            refreshStatus()
        }
        SuperResolutionPipeline.shared.reloadModel()
    }

    public func removeModel(id: String) throws {
        let fm = FileManager.default
        let url = compiledModelURL(for: id)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        if activeModelID == id {
            activeModelID = nil
        }
        refreshStatus()
        SuperResolutionPipeline.shared.reloadModel()
    }

    public func removeInstalledModel() throws {
        if let id = activeModelID {
            try removeModel(id: id)
        } else if let first = installedModelIDs.first {
            try removeModel(id: first)
        }
    }

    // MARK: - ZIP Extraction & Artifact Discovery

    public static func extractZipArchive(at zipURL: URL, to destinationDirectory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let reader = try ZipArchiveReader(url: zipURL)

        for entry in reader.allEntries {
            let cleanPath = entry.path.replacingOccurrences(of: "\\", with: "/")
            if cleanPath.isEmpty || cleanPath.hasPrefix("__MACOSX/") || cleanPath.contains("/__MACOSX/") {
                continue
            }
            if cleanPath.contains("..") { continue }

            let target = destinationDirectory.appendingPathComponent(cleanPath)
            if cleanPath.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try reader.readEntryData(entry)
                try data.write(to: target, options: .atomic)
            }
        }
    }

    public static func locateModelArtifact(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var mlmodelFallback: URL?
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ext == "mlmodelc" || ext == "mlpackage" {
                return url
            }
            if ext == "mlmodel" && mlmodelFallback == nil {
                mlmodelFallback = url
            }
        }
        return mlmodelFallback
    }

    // MARK: - Download Helper with Progress

    private func performDownload(url: URL, modelID: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = ModelDownloadSessionDelegate(
                onProgress: { [weak self] ratio in
                    Task { @MainActor in
                        self?.downloadStages[modelID] = .downloading(progress: ratio)
                        self?.status = .downloading(progress: ratio)
                    }
                },
                onFinish: { result in
                    continuation.resume(with: result)
                }
            )
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let downloadTask = session.downloadTask(with: url)
            self.activeDownloadTasks[modelID] = downloadTask
            downloadTask.resume()
        }
    }

    private func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}

private final class ModelDownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let onFinish: @Sendable (Result<URL, Error>) -> Void
    private var completed = false
    private let lock = NSLock()

    init(
        onProgress: @escaping @Sendable (Double) -> Void,
        onFinish: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    private func finishOnce(_ result: Result<URL, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return }
        completed = true
        onFinish(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
            onProgress(ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finishOnce(.failure(ModelDownloadError.httpError(http.statusCode)))
            session.finishTasksAndInvalidate()
            return
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai_download_\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finishOnce(.success(dest))
        } catch {
            finishOnce(.failure(error))
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishOnce(.failure(error))
            session.finishTasksAndInvalidate()
        }
    }
}

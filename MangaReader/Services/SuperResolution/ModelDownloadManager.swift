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

public enum AIModelCategory: String, CaseIterable, Sendable, Identifiable {
    case bwManga
    case colorIllustration

    public var id: String { rawValue }

    public var sectionTitle: String {
        switch self {
        case .bwManga: return "黑白漫画专用（网点与微小文字精修）"
        case .colorIllustration: return "彩色插画 / 全彩条漫专用"
        }
    }
}

public struct AIModelPreset: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let badge: String
    public let subtitle: String
    public let category: AIModelCategory
    public let repoPath: String
    public let fileName: String
    public let expectedSizeBytes: Int64
    public let licenseName: String
    public let allowsCommercialUse: Bool

    /// 兼容现有设置界面的许可展示文案。
    public var license: String {
        guard !licenseName.isEmpty else { return "" }
        return allowsCommercialUse ? licenseName : "\(licenseName)（非商业）"
    }

    public init(
        id: String,
        displayName: String,
        badge: String,
        subtitle: String,
        category: AIModelCategory = .bwManga,
        repoPath: String,
        fileName: String,
        expectedSizeBytes: Int64,
        licenseName: String = "",
        allowsCommercialUse: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.badge = badge
        self.subtitle = subtitle
        self.category = category
        self.repoPath = repoPath
        self.fileName = fileName
        self.expectedSizeBytes = expectedSizeBytes
        self.licenseName = licenseName
        self.allowsCommercialUse = allowsCommercialUse
    }

    public func downloadURL(mirror: AIModelMirror) -> URL? {
        URL(string: "\(mirror.baseHost)/\(repoPath)/resolve/main/\(fileName)")
    }

    public var formattedSize: String {
        StorageBreakdown.format(expectedSizeBytes)
    }

    /// 端侧极致画质 Core ML (FP16 小瓦片) 漫画与插画专用模型库
    public static let catalog: [AIModelPreset] = [
        AIModelPreset(
            id: "MangaJaNai-V1-2x-1600p",
            displayName: "MangaJaNai V1 (1600p)",
            badge: "黑白首选",
            subtitle: "23 层 ESRGAN · 电子版黑白日漫网点与微小假名/汉字还原天花板 (2×)",
            category: .bwManga,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "MangaJaNai-V1-2x-1600p.mlpackage.zip",
            expectedSizeBytes: 30_903_197,
            licenseName: "CC BY-NC 4.0",
            allowsCommercialUse: false
        ),
        AIModelPreset(
            id: "MangaJaNai-V1-2x-1400p",
            displayName: "MangaJaNai V1 (1400p)",
            badge: "中清电子版",
            subtitle: "23 层 ESRGAN · 适配 1200p–1400p 常见单行本电子源 (2×)",
            category: .bwManga,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "MangaJaNai-V1-2x-1400p.mlpackage.zip",
            expectedSizeBytes: 30_903_494,
            licenseName: "CC BY-NC 4.0",
            allowsCommercialUse: false
        ),
        AIModelPreset(
            id: "Waifu2x-SwinUNet-ArtScan-4x",
            displayName: "Waifu2x Swin-UNet (扫图)",
            badge: "扫图零幻觉",
            subtitle: "Swin-UNet art_scan · 泛黄纸底、民间汉化杂分辨率与复杂网点泛化最稳",
            category: .bwManga,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "Waifu2x-SwinUNet-ArtScan-4x.mlpackage.zip",
            expectedSizeBytes: 8_103_624,
            licenseName: "MIT",
            allowsCommercialUse: true
        ),
        AIModelPreset(
            id: "Waifu2x-CUNet-Art-2x",
            displayName: "Waifu2x CUNet (轻量兼容)",
            badge: "极速兜底",
            subtitle: "纯卷积架构 · 100% Neural Engine 加速，低发热高兼容 (2×)",
            category: .bwManga,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "Waifu2x-CUNet-Art-2x.mlpackage.zip",
            expectedSizeBytes: 2_391_053,
            licenseName: "MIT",
            allowsCommercialUse: true
        ),
        AIModelPreset(
            id: "IllustrationJaNai-V3-2x-FDAT-M",
            displayName: "IllustrationJaNai V3 (FDAT)",
            badge: "彩漫首选",
            subtitle: "原生 2× FDAT M · 彩漫条漫与精细立绘纹理重建、去压缩块第一梯队",
            category: .colorIllustration,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "IllustrationJaNai-V3-2x-FDAT-M.mlpackage.zip",
            expectedSizeBytes: 7_486_286,
            licenseName: "CC BY-NC-SA 4.0",
            allowsCommercialUse: false
        ),
        AIModelPreset(
            id: "Waifu2x-SwinUNet-Art-2x",
            displayName: "Waifu2x Swin-UNet (厚涂/水彩)",
            badge: "忠实原笔触",
            subtitle: "Swin-UNet art (noise=0) · 死守画师笔刷与纸面肌理，不做风格重绘 (2×)",
            category: .colorIllustration,
            repoPath: "22ppw/manga-reader-coreml-models",
            fileName: "Waifu2x-SwinUNet-Art-2x.mlpackage.zip",
            expectedSizeBytes: 7_091_510,
            licenseName: "MIT",
            allowsCommercialUse: true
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
    private static let bwModelDefaultsKey = "com.mangareader.ai.bwModelID"
    private static let colorModelDefaultsKey = "com.mangareader.ai.colorModelID"
    private static let autoColorRoutingDefaultsKey = "com.mangareader.ai.autoColorRouting"
    private static let legacyModelID = "RealCUGAN"

    public let modelsDirectory: URL
    public private(set) var status: AIModelStatus = .notInstalled
    public private(set) var installedModelIDs: Set<String> = []
    public private(set) var activeModelID: String?
    public private(set) var downloadStages: [String: AIModelDownloadStage] = [:]

    public var bwModelID: String? {
        didSet {
            if let bwModelID {
                UserDefaults.standard.set(bwModelID, forKey: Self.bwModelDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.bwModelDefaultsKey)
            }
        }
    }

    public var colorModelID: String? {
        didSet {
            if let colorModelID {
                UserDefaults.standard.set(colorModelID, forKey: Self.colorModelDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.colorModelDefaultsKey)
            }
        }
    }

    public var autoColorRoutingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoColorRoutingEnabled, forKey: Self.autoColorRoutingDefaultsKey)
        }
    }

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
        self.bwModelID = UserDefaults.standard.string(forKey: Self.bwModelDefaultsKey)
        self.colorModelID = UserDefaults.standard.string(forKey: Self.colorModelDefaultsKey)
        self.autoColorRoutingEnabled = UserDefaults.standard.object(forKey: Self.autoColorRoutingDefaultsKey) as? Bool ?? true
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

    public func displayName(for modelID: String?) -> String {
        guard let id = modelID, installedModelIDs.contains(id) else {
            return "内置轻量增强"
        }
        if let preset = AIModelPreset.catalog.first(where: { $0.id == id }) {
            return preset.displayName
        }
        return id
    }

    public var activeModelDisplayName: String {
        displayName(for: activeModelID)
    }

    /// 是否已同时具备黑白与彩页两套不同的已安装模型并启用自动路由
    public var isDualModelAutoRoutingActive: Bool {
        guard autoColorRoutingEnabled,
              let bw = bwModelID, installedModelIDs.contains(bw),
              let color = colorModelID, installedModelIDs.contains(color) else {
            return false
        }
        return bw != color
    }

    /// 根据页面色彩类型解析应使用的模型 ID（开启自动路由且对应槽位已安装时自动分流）
    public func resolveModelID(for colorType: PageColorType) -> String? {
        if autoColorRoutingEnabled {
            switch colorType {
            case .grayscale:
                if let bw = bwModelID, installedModelIDs.contains(bw) { return bw }
            case .color:
                if let color = colorModelID, installedModelIDs.contains(color) { return color }
            }
        }
        if let active = activeModelID, installedModelIDs.contains(active) {
            return active
        }
        return nil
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

        // 自动维护黑白 / 彩页双槽位有效性，并在首次安装对应类别模型时自动绑定
        if let bw = bwModelID, !ids.contains(bw) { bwModelID = nil }
        if let color = colorModelID, !ids.contains(color) { colorModelID = nil }
        if bwModelID == nil {
            bwModelID = AIModelPreset.catalog.first(where: { $0.category == .bwManga && ids.contains($0.id) })?.id
        }
        if colorModelID == nil {
            colorModelID = AIModelPreset.catalog.first(where: { $0.category == .colorIllustration && ids.contains($0.id) })?.id
        }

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

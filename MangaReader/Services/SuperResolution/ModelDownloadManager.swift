import Foundation
import CoreML
import Observation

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

/// 端侧 Core ML 模型按需管理器（支持从「文件」导入 .mlpackage/.mlmodelc 端侧编译，或按需下载至 Application Support，Sprint 4）
@Observable
public final class ModelDownloadManager: @unchecked Sendable {
    public static let shared = ModelDownloadManager()

    public let modelsDirectory: URL
    public private(set) var status: AIModelStatus = .notInstalled

    public init(rootDirectory: URL? = nil) {
        let base = rootDirectory ?? StorageManager.shared.rootDirectory
        self.modelsDirectory = base.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        refreshStatus()
    }

    public var compiledModelURL: URL {
        modelsDirectory.appendingPathComponent("RealCUGAN.mlmodelc", isDirectory: true)
    }

    public var isModelInstalled: Bool {
        FileManager.default.fileExists(atPath: compiledModelURL.path)
    }

    public func refreshStatus() {
        if isModelInstalled {
            let size = directorySize(at: compiledModelURL)
            status = .installed(sizeBytes: size)
        } else {
            status = .notInstalled
        }
    }

    /// 导入本地 .mlmodel / .mlpackage / .mlmodelc 并在端侧编译落盘
    public func installModel(from sourceURL: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.lowercased()
        let finalCompiledURL: URL
        if ext == "mlmodelc" {
            finalCompiledURL = sourceURL
        } else {
            finalCompiledURL = try await MLModel.compileModel(at: sourceURL)
        }

        if fm.fileExists(atPath: compiledModelURL.path) {
            try fm.removeItem(at: compiledModelURL)
        }
        try fm.copyItem(at: finalCompiledURL, to: compiledModelURL)

        await MainActor.run {
            refreshStatus()
        }
        SuperResolutionPipeline.shared.reloadModel()
    }

    public func removeInstalledModel() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: compiledModelURL.path) {
            try fm.removeItem(at: compiledModelURL)
        }
        refreshStatus()
        SuperResolutionPipeline.shared.reloadModel()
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

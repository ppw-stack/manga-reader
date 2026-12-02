import Foundation
import CoreGraphics
import CoreImage
import CoreML

public struct ImageTileSpec: Sendable, Equatable {
    /// 含 Overlap Padding 的源图裁切区域
    public let paddedSourceRect: CGRect
    /// 不含 Overlap 的有效内容在源图中的区域
    public let validSourceRect: CGRect
    /// 有效内容在 paddedSourceRect 内部的相对裁切区域
    public let innerValidRect: CGRect
}

/// 512×512（带 Overlap Padding）分块规划器 (SPEC §7.5)
public enum TileGridPlanner {
    public static let defaultTileSize: Int = 512
    public static let defaultOverlap: Int = 16

    public static func planTiles(
        imageWidth: Int,
        imageHeight: Int,
        tileSize: Int = defaultTileSize,
        overlap: Int = defaultOverlap
    ) -> [ImageTileSpec] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        let safeTile = max(64, tileSize)
        let safeOverlap = max(0, min(overlap, safeTile / 4))

        var specs: [ImageTileSpec] = []
        var y = 0
        while y < imageHeight {
            let validH = min(safeTile, imageHeight - y)
            let padTop = max(0, y - safeOverlap)
            let padBottom = min(imageHeight, y + validH + safeOverlap)

            var x = 0
            while x < imageWidth {
                let validW = min(safeTile, imageWidth - x)
                let padLeft = max(0, x - safeOverlap)
                let padRight = min(imageWidth, x + validW + safeOverlap)

                let padded = CGRect(x: padLeft, y: padTop, width: padRight - padLeft, height: padBottom - padTop)
                let valid = CGRect(x: x, y: y, width: validW, height: validH)
                let inner = CGRect(x: x - padLeft, y: y - padTop, width: validW, height: validH)

                specs.append(ImageTileSpec(paddedSourceRect: padded, validSourceRect: valid, innerValidRect: inner))
                x += validW
            }
            y += validH
        }
        return specs
    }
}

/// 端侧 Core ML 分块超分去噪管线 (SPEC §2.1 & §7.5)
/// 配置 computeUnits = .all 优先走 Apple Neural Engine；
/// 若未内置 .mlmodelc 权重，则自动降级为 Core Image 保网点降噪 / 2× Lanczos 锐化增强，保证全流程稳定可用。
public final class SuperResolutionPipeline: @unchecked Sendable {
    public static let shared = SuperResolutionPipeline()

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private var model: MLModel?

    public init(compiledModelURL: URL? = nil) {
        self.model = Self.loadModel(customURL: compiledModelURL)
    }

    public var isCoreMLModelLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return model != nil
    }

    public func reloadModel(customURL: URL? = nil) {
        let loaded = Self.loadModel(customURL: customURL)
        lock.lock()
        self.model = loaded
        lock.unlock()
    }

    private static func loadModel(customURL: URL?) -> MLModel? {
        let config = MLModelConfiguration()
        config.computeUnits = .all // 优先 Apple Neural Engine (SPEC §7.5)
        if let url = customURL, let m = try? MLModel(contentsOf: url, configuration: config) {
            return m
        }
        let installedURL = ModelDownloadManager.shared.compiledModelURL
        if FileManager.default.fileExists(atPath: installedURL.path),
           let m = try? MLModel(contentsOf: installedURL, configuration: config) {
            return m
        }
        if let bundled = Bundle.main.url(forResource: "RealCUGAN", withExtension: "mlmodelc"),
           let m = try? MLModel(contentsOf: bundled, configuration: config) {
            return m
        }
        return nil
    }

    /// 异步分块增强：preserveScreentone == true 时 1× 保网点降噪，false 时 2× 超分放大
    public func enhance(
        image: CGImage,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        tileSize: Int = TileGridPlanner.defaultTileSize,
        overlap: Int = TileGridPlanner.defaultOverlap
    ) async -> CGImage {
        await Task.detached(priority: .userInitiated) { [self] in
            self.enhanceSync(
                image: image,
                strength: strength,
                preserveScreentone: preserveScreentone,
                tileSize: tileSize,
                overlap: overlap
            )
        }.value
    }

    public func enhanceSync(
        image: CGImage,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        tileSize: Int = TileGridPlanner.defaultTileSize,
        overlap: Int = TileGridPlanner.defaultOverlap
    ) -> CGImage {
        let scaleFactor: Int = preserveScreentone ? 1 : 2
        let outWidth = image.width * scaleFactor
        let outHeight = image.height * scaleFactor

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let outputCtx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        let tiles = TileGridPlanner.planTiles(
            imageWidth: image.width,
            imageHeight: image.height,
            tileSize: tileSize,
            overlap: overlap
        )

        for tile in tiles {
            autoreleasepool {
                guard let croppedTile = image.cropping(to: tile.paddedSourceRect) else { return }
                let processedTile = processSingleTile(
                    croppedTile,
                    strength: strength,
                    scaleFactor: scaleFactor
                )

                // 从处理后的分块中裁出不含 Overlap Padding 的有效区域，拼接到最终画布
                let scaledInner = CGRect(
                    x: tile.innerValidRect.origin.x * CGFloat(scaleFactor),
                    y: tile.innerValidRect.origin.y * CGFloat(scaleFactor),
                    width: tile.innerValidRect.width * CGFloat(scaleFactor),
                    height: tile.innerValidRect.height * CGFloat(scaleFactor)
                )
                guard let validTile = processedTile.cropping(to: scaledInner) else { return }

                // CGContext 原点在左下角，需要翻转 Y 坐标
                let destY = CGFloat(outHeight) - (tile.validSourceRect.origin.y + tile.validSourceRect.height) * CGFloat(scaleFactor)
                let destRect = CGRect(
                    x: tile.validSourceRect.origin.x * CGFloat(scaleFactor),
                    y: destY,
                    width: tile.validSourceRect.width * CGFloat(scaleFactor),
                    height: tile.validSourceRect.height * CGFloat(scaleFactor)
                )
                outputCtx.draw(validTile, in: destRect)
            }
        }

        return outputCtx.makeImage() ?? image
    }

    private func processSingleTile(
        _ tile: CGImage,
        strength: AISuperResStrength,
        scaleFactor: Int
    ) -> CGImage {
        // 若已加载 Core ML 模型，优先走 Neural Engine 分块推理
        lock.lock()
        let activeModel = model
        lock.unlock()
        if let activeModel, let mlOutput = runCoreMLInference(on: tile, using: activeModel) {
            return mlOutput
        }

        var ciImage = CIImage(cgImage: tile)

        // 1. 轻度/标准/强力 降噪与锐化参数（保网点模式下控制降噪强度防止网点糊化）
        let noiseLevel: Double
        let sharpness: Double
        switch strength {
        case .light:
            noiseLevel = 0.015
            sharpness = 0.35
        case .standard:
            noiseLevel = 0.025
            sharpness = 0.55
        case .strong:
            noiseLevel = 0.04
            sharpness = 0.75
        }

        if let denoise = CIFilter(name: "CINoiseReduction") {
            denoise.setValue(ciImage, forKey: kCIInputImageKey)
            denoise.setValue(noiseLevel, forKey: "inputNoiseLevel")
            denoise.setValue(sharpness, forKey: "inputSharpness")
            if let out = denoise.outputImage {
                ciImage = out
            }
        }

        if scaleFactor > 1, let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ciImage, forKey: kCIInputImageKey)
            lanczos.setValue(Double(scaleFactor), forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = lanczos.outputImage {
                ciImage = out
            }
        }

        let targetRect = CGRect(
            x: 0,
            y: 0,
            width: tile.width * scaleFactor,
            height: tile.height * scaleFactor
        )
        return ciContext.createCGImage(ciImage, from: targetRect) ?? tile
    }

    private func runCoreMLInference(on tile: CGImage, using mlModel: MLModel) -> CGImage? {
        guard let inputDesc = mlModel.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image }),
              let outputDesc = mlModel.modelDescription.outputDescriptionsByName.first(where: { $0.value.type == .image }) else {
            return nil
        }
        guard let inputFeature = try? MLFeatureValue(cgImage: tile, constraint: inputDesc.value.imageConstraint!),
              let provider = try? MLDictionaryFeatureProvider(dictionary: [inputDesc.key: inputFeature]),
              let result = try? mlModel.prediction(from: provider),
              let pixelBuffer = result.featureValue(for: outputDesc.key)?.imageBufferValue else {
            return nil
        }
        let outCI = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(outCI, from: outCI.extent)
    }
}

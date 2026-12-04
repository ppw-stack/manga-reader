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

public enum SuperResolutionQualityMode: String, Sendable, Equatable {
    /// 实时阅读模式：限制工作长边以兼顾翻页响应速度
    case realtime
    /// 离线全量精修模式：放宽工作边长至 2048px，保留 1400p/1600p 电子漫画完整细节
    case offlineMaxQuality
}

/// 端侧 Core ML 分块超分去噪管线 (SPEC §2.1 & §7.5)
/// 配置 computeUnits = .all 优先走 Apple Neural Engine；
/// 若未内置 .mlmodelc 权重，则自动降级为 Core Image 保网点降噪 / 2× Lanczos 锐化增强，保证全流程稳定可用。
public final class SuperResolutionPipeline: @unchecked Sendable {
    public static let shared = SuperResolutionPipeline()

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private var model: MLModel?
    private var loadedModelID: String?
    private let customModelURL: URL?

    public init(compiledModelURL: URL? = nil) {
        self.customModelURL = compiledModelURL
        let (loaded, id) = Self.loadModel(customURL: compiledModelURL, preferredModelID: nil)
        self.model = loaded
        self.loadedModelID = id
    }

    public var isCoreMLModelLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return model != nil
    }

    public func reloadModel(customURL: URL? = nil, preferredModelID: String? = nil) {
        let (loaded, id) = Self.loadModel(customURL: customURL ?? customModelURL, preferredModelID: preferredModelID)
        lock.lock()
        self.model = loaded
        self.loadedModelID = id
        lock.unlock()
    }

    private func ensureModelLoaded(preferredModelID: String?) -> MLModel? {
        guard let preferredModelID, customModelURL == nil else {
            lock.lock(); defer { lock.unlock() }
            return model
        }
        lock.lock()
        if loadedModelID == preferredModelID, let existing = model {
            lock.unlock()
            return existing
        }
        lock.unlock()

        // 单槽位按需切换，释放旧模型避免双模型常驻触发 iOS OOM
        let (loaded, id) = Self.loadModel(customURL: nil, preferredModelID: preferredModelID)
        lock.lock()
        self.model = loaded
        self.loadedModelID = id
        lock.unlock()
        return loaded
    }

    private static func loadModel(customURL: URL?, preferredModelID: String?) -> (MLModel?, String?) {
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        // iOS 模拟器无 Apple Neural Engine，且模拟 GPU 执行 fp16 MIL 模型易输出全零黑图，强制走 CPU 保证正确
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all // 真机优先 Apple Neural Engine (SPEC §7.5)
        #endif
        if let url = customURL {
            if let m = try? MLModel(contentsOf: url, configuration: config) {
                return (m, url.deletingPathExtension().lastPathComponent)
            }
            return (nil, nil)
        }
        if let preferredModelID {
            let preferredURL = ModelDownloadManager.shared.compiledModelURL(for: preferredModelID)
            if FileManager.default.fileExists(atPath: preferredURL.path),
               let m = try? MLModel(contentsOf: preferredURL, configuration: config) {
                return (m, preferredModelID)
            }
        }
        let installedURL = ModelDownloadManager.shared.compiledModelURL
        if FileManager.default.fileExists(atPath: installedURL.path),
           let m = try? MLModel(contentsOf: installedURL, configuration: config) {
            return (m, installedURL.deletingPathExtension().lastPathComponent)
        }
        if let bundled = Bundle.main.url(forResource: "RealCUGAN", withExtension: "mlmodelc"),
           let m = try? MLModel(contentsOf: bundled, configuration: config) {
            return (m, "RealCUGAN")
        }
        return (nil, nil)
    }

    /// 异步分块增强：preserveScreentone == true 时 1× 保网点降噪，false 时 2× 超分放大
    public func enhance(
        image: CGImage,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        qualityMode: SuperResolutionQualityMode = .realtime,
        preferredModelID: String? = nil,
        tileSize: Int = TileGridPlanner.defaultTileSize,
        overlap: Int = TileGridPlanner.defaultOverlap,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> CGImage {
        await Task.detached(priority: .userInitiated) { [self] in
            self.enhanceSync(
                image: image,
                strength: strength,
                preserveScreentone: preserveScreentone,
                qualityMode: qualityMode,
                preferredModelID: preferredModelID,
                tileSize: tileSize,
                overlap: overlap,
                onProgress: onProgress
            )
        }.value
    }

    public func enhanceSync(
        image: CGImage,
        strength: AISuperResStrength,
        preserveScreentone: Bool,
        qualityMode: SuperResolutionQualityMode = .realtime,
        preferredModelID: String? = nil,
        tileSize: Int = TileGridPlanner.defaultTileSize,
        overlap: Int = TileGridPlanner.defaultOverlap,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) -> CGImage {
        let activeModel = ensureModelLoaded(preferredModelID: preferredModelID)
        let scaleFactor: Int = preserveScreentone ? 1 : 2

        // 若已加载固定小尺寸 MLMultiArray 模型（128×128 / 192×192 / 256×256），
        // 离线精修模式放宽输入上限至 2048px 保留原图细节，实时阅读模式控制长边兼顾流畅度；
        // 重叠区锁定 16-20px 消除分块接缝。
        let workingImage: CGImage
        let effectiveTileSize: Int
        let effectiveOverlap: Int
        let tileScaleFactor: Int
        if let spec = modelTileSpec(for: activeModel) {
            let maxEdge = max(image.width, image.height)
            let maxWorkingEdge: Int
            switch qualityMode {
            case .offlineMaxQuality:
                maxWorkingEdge = 2048
            case .realtime:
                maxWorkingEdge = preserveScreentone ? 1440 : 960
            }
            if maxEdge > maxWorkingEdge {
                let ratio = Double(maxWorkingEdge) / Double(maxEdge)
                let newW = max(64, Int((Double(image.width) * ratio).rounded()))
                let newH = max(64, Int((Double(image.height) * ratio).rounded()))
                workingImage = resizeCGImage(image, toWidth: newW, height: newH)
            } else {
                workingImage = image
            }
            effectiveOverlap = min(max(16, spec.tileDim / 8), min(20, spec.tileDim / 4))
            effectiveTileSize = max(64, spec.tileDim - effectiveOverlap * 2)
            tileScaleFactor = preserveScreentone ? 1 : min(max(1, spec.nativeScale), 2)
        } else {
            workingImage = image
            effectiveTileSize = tileSize
            effectiveOverlap = overlap
            tileScaleFactor = scaleFactor
        }

        let outWidth = workingImage.width * tileScaleFactor
        let outHeight = workingImage.height * tileScaleFactor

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
            imageWidth: workingImage.width,
            imageHeight: workingImage.height,
            tileSize: effectiveTileSize,
            overlap: effectiveOverlap
        )

        onProgress?(0, tiles.count)

        for (index, tile) in tiles.enumerated() {
            autoreleasepool {
                guard let croppedTile = workingImage.cropping(to: tile.paddedSourceRect) else { return }
                let processedTile = processSingleTile(
                    croppedTile,
                    activeModel: activeModel,
                    strength: strength,
                    scaleFactor: tileScaleFactor
                )

                // 从处理后的分块中裁出不含 Overlap Padding 的有效区域，拼接到最终画布
                let scaledInner = CGRect(
                    x: tile.innerValidRect.origin.x * CGFloat(tileScaleFactor),
                    y: tile.innerValidRect.origin.y * CGFloat(tileScaleFactor),
                    width: tile.innerValidRect.width * CGFloat(tileScaleFactor),
                    height: tile.innerValidRect.height * CGFloat(tileScaleFactor)
                )
                guard let validTile = processedTile.cropping(to: scaledInner) else { return }

                // CGContext 原点在左下角，需要翻转 Y 坐标
                let destY = CGFloat(outHeight) - (tile.validSourceRect.origin.y + tile.validSourceRect.height) * CGFloat(tileScaleFactor)
                let destRect = CGRect(
                    x: tile.validSourceRect.origin.x * CGFloat(tileScaleFactor),
                    y: destY,
                    width: tile.validSourceRect.width * CGFloat(tileScaleFactor),
                    height: tile.validSourceRect.height * CGFloat(tileScaleFactor)
                )
                outputCtx.draw(validTile, in: destRect)
            }
            onProgress?(index + 1, tiles.count)
        }

        return outputCtx.makeImage() ?? image
    }

    private func processSingleTile(
        _ tile: CGImage,
        activeModel: MLModel?,
        strength: AISuperResStrength,
        scaleFactor: Int
    ) -> CGImage {
        // 若已加载 Core ML 模型，优先走 Neural Engine 分块推理
        if let activeModel, let mlOutput = runCoreMLInference(on: tile, using: activeModel, targetScaleFactor: scaleFactor) {
            let alpha = Self.coreMLBlendAlpha(for: strength)
            return Self.blend(enhanced: mlOutput, withOriginal: tile, alpha: alpha)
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

        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(ciImage, forKey: kCIInputImageKey)
            unsharp.setValue(1.5, forKey: kCIInputRadiusKey)
            unsharp.setValue(sharpness, forKey: kCIInputIntensityKey)
            if let out = unsharp.outputImage {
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

    private func modelTileSpec(for activeModel: MLModel?) -> (tileDim: Int, nativeScale: Int)? {
        guard let activeModel,
              let inputDesc = activeModel.modelDescription.inputDescriptionsByName.values.first(where: { $0.type == .multiArray }),
              let inShape = inputDesc.multiArrayConstraint?.shape,
              inShape.count == 4 else {
            return nil
        }
        let inH = inShape[2].intValue
        let inW = inShape[3].intValue
        let dim = min(inH, inW)
        guard dim >= 64 else { return nil }

        var nativeScale = 2
        if let outputDesc = activeModel.modelDescription.outputDescriptionsByName.values.first(where: { $0.type == .multiArray }),
           let outShape = outputDesc.multiArrayConstraint?.shape,
           outShape.count == 4, inH > 0 {
            let outH = outShape[2].intValue
            if outH >= inH {
                nativeScale = max(1, Int((Double(outH) / Double(inH)).rounded()))
            }
        }
        return (dim, nativeScale)
    }

    private func runCoreMLInference(on tile: CGImage, using mlModel: MLModel, targetScaleFactor: Int) -> CGImage? {
        let targetW = max(1, tile.width * targetScaleFactor)
        let targetH = max(1, tile.height * targetScaleFactor)

        // 路径 A：CVPixelBuffer (.image) 模型
        if let inputDesc = mlModel.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image }),
           let outputDesc = mlModel.modelDescription.outputDescriptionsByName.first(where: { $0.value.type == .image }),
           let constraint = inputDesc.value.imageConstraint,
           let inputFeature = try? MLFeatureValue(cgImage: tile, constraint: constraint),
           let provider = try? MLDictionaryFeatureProvider(dictionary: [inputDesc.key: inputFeature]),
           let result = try? mlModel.prediction(from: provider),
           let pixelBuffer = result.featureValue(for: outputDesc.key)?.imageBufferValue {
            let outCI = CIImage(cvPixelBuffer: pixelBuffer)
            if let rawOut = ciContext.createCGImage(outCI, from: outCI.extent) {
                return resizeCGImage(rawOut, toWidth: targetW, height: targetH)
            }
        }

        // 路径 B：MLMultiArray (1, 3, H, W) Float16 / Float32 模型（如 Real-ESRGAN / MangaJPEGLQ）
        if let inputDesc = mlModel.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .multiArray }),
           let outputDesc = mlModel.modelDescription.outputDescriptionsByName.first(where: { $0.value.type == .multiArray }),
           let constraint = inputDesc.value.multiArrayConstraint,
           constraint.shape.count == 4 {
            let inH = constraint.shape[2].intValue
            let inW = constraint.shape[3].intValue
            guard inH > 0, inW > 0,
                  let inputArray = Self.makeNCHWMultiArray(from: tile, width: inW, height: inH, dataType: constraint.dataType),
                  let provider = try? MLDictionaryFeatureProvider(dictionary: [inputDesc.key: MLFeatureValue(multiArray: inputArray)]),
                  let result = try? mlModel.prediction(from: provider),
                  let outputArray = result.featureValue(for: outputDesc.key)?.multiArrayValue,
                  let rawOut = Self.makeCGImage(fromNCHW: outputArray) else {
                return nil
            }
            return resizeCGImage(rawOut, toWidth: targetW, height: targetH)
        }

        return nil
    }

    /// Core ML 超分输出与原图的线性融合权重（轻度 45% / 标准 75% / 强力 100%）
    public static func coreMLBlendAlpha(for strength: AISuperResStrength) -> CGFloat {
        switch strength {
        case .light: return 0.45
        case .standard: return 0.75
        case .strong: return 1.0
        }
    }

    /// 将超分输出与原图按指定透明度融合（alpha == 1.0 时零拷贝直接返回超分图）
    public static func blend(enhanced: CGImage, withOriginal original: CGImage, alpha: CGFloat) -> CGImage {
        let clamped = min(max(alpha, 0), 1)
        if clamped >= 0.999 { return enhanced }
        let width = enhanced.width
        let height = enhanced.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return enhanced
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.interpolationQuality = .high
        ctx.draw(original, in: rect)
        if clamped > 0.001 {
            ctx.setAlpha(clamped)
            ctx.draw(enhanced, in: rect)
        }
        return ctx.makeImage() ?? enhanced
    }

    private func resizeCGImage(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage {
        if image.width == width && image.height == height { return image }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }

    /// 将 CGImage 转为 NCHW [1, 3, H, W] 归一化 [0, 1] 的 MLMultiArray（支持 Float16 / Float32，严格遵循 strides 与安全内存生命周期）
    public static func makeNCHWMultiArray(
        from image: CGImage,
        width: Int,
        height: Int,
        dataType: MLMultiArrayDataType
    ) -> MLMultiArray? {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let drewOK: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: basePtr,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewOK else { return nil }

        guard let array = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: height), NSNumber(value: width)],
            dataType: dataType
        ) else {
            return nil
        }

        let inv255: Float = 1.0 / 255.0
        array.withUnsafeMutableBytes { rawPtr, strides in
            let sC = strides[1]
            let sH = strides[2]
            let sW = strides[3]

            switch dataType {
            case .float32:
                let ptr = rawPtr.bindMemory(to: Float.self)
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        ptr[col] = Float(rgba[p]) * inv255
                        ptr[sC + col] = Float(rgba[p + 1]) * inv255
                        ptr[sC * 2 + col] = Float(rgba[p + 2]) * inv255
                    }
                }
            #if arch(arm64)
            case .float16:
                let ptr = rawPtr.bindMemory(to: Float16.self)
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        ptr[col] = Float16(Float(rgba[p]) * inv255)
                        ptr[sC + col] = Float16(Float(rgba[p + 1]) * inv255)
                        ptr[sC * 2 + col] = Float16(Float(rgba[p + 2]) * inv255)
                    }
                }
            #endif
            default:
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        array[col] = NSNumber(value: Float(rgba[p]) * inv255)
                        array[sC + col] = NSNumber(value: Float(rgba[p + 1]) * inv255)
                        array[sC * 2 + col] = NSNumber(value: Float(rgba[p + 2]) * inv255)
                    }
                }
            }
        }
        return array
    }

    /// 将 NCHW [1, 3, H, W] 归一化 [0, 1] 的 MLMultiArray 还原为 CGImage（安全读取 IOSurface 同步内存与 strides）
    public static func makeCGImage(fromNCHW array: MLMultiArray) -> CGImage? {
        guard array.shape.count == 4, array.shape[1].intValue >= 3 else { return nil }
        let height = array.shape[2].intValue
        let width = array.shape[3].intValue
        guard width > 0, height > 0 else { return nil }

        let sC = array.strides[1].intValue
        let sH = array.strides[2].intValue
        let sW = array.strides[3].intValue
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        var maxByte: UInt8 = 0

        @inline(__always)
        func toByte(_ v: Float) -> UInt8 {
            guard v.isFinite else { return 0 }
            let clamped = min(max(v, 0.0), 1.0)
            let b = UInt8((clamped * 255.0 + 0.5))
            if b > maxByte { maxByte = b }
            return b
        }

        array.withUnsafeBytes { rawPtr in
            switch array.dataType {
            case .float32:
                let ptr = rawPtr.bindMemory(to: Float.self)
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        rgba[p] = toByte(ptr[col])
                        rgba[p + 1] = toByte(ptr[sC + col])
                        rgba[p + 2] = toByte(ptr[sC * 2 + col])
                    }
                }
            #if arch(arm64)
            case .float16:
                let ptr = rawPtr.bindMemory(to: Float16.self)
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        rgba[p] = toByte(Float(ptr[col]))
                        rgba[p + 1] = toByte(Float(ptr[sC + col]))
                        rgba[p + 2] = toByte(Float(ptr[sC * 2 + col]))
                    }
                }
            #endif
            default:
                for y in 0..<height {
                    let rowBase = y * sH
                    let rgbaRow = y * width * 4
                    for x in 0..<width {
                        let p = rgbaRow + x * 4
                        let col = rowBase + x * sW
                        rgba[p] = toByte(array[col].floatValue)
                        rgba[p + 1] = toByte(array[sC + col].floatValue)
                        rgba[p + 2] = toByte(array[sC * 2 + col].floatValue)
                    }
                }
            }
        }

        // 防护：若模型输出全黑（如模拟器 GPU fp16 异常），返回 nil 触发回退，避免渲染出黑屏页
        guard maxByte > 2 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

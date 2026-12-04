import Foundation
import CoreGraphics

public enum PageColorType: String, Sendable, Equatable {
    case grayscale
    case color
}

/// 轻量级黑白 / 彩页像素分类器（SPEC §5.3）：
/// 下采样至 64×64 统计 RGB 通道最大差值占比（耗时 < 1ms，容忍轻度泛黄纸底），
/// 用于将黑白漫画自动路由至 MangaJaNai / Waifu2x art_scan，彩页自动路由至 IllustrationJaNai / Waifu2x art。
public enum PageColorClassifier {
    public static let defaultSampleSize: Int = 64
    /// 单像素 RGB 通道最大差值阈值（18/255 ≈ 7%，可容忍老旧泛黄纸底扫图不被误判为彩页）
    public static let defaultChromaThreshold: UInt8 = 18
    /// 彩色像素占比阈值（2.5%）
    public static let defaultColorRatioThreshold: Double = 0.025

    public static func colorPixelRatio(
        of image: CGImage,
        sampleSize: Int = defaultSampleSize,
        chromaThreshold: UInt8 = defaultChromaThreshold
    ) -> Double {
        let side = max(8, min(sampleSize, 128))
        let bytesPerRow = side * 4
        var rgba = [UInt8](repeating: 0, count: side * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let drew: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drew else { return 0 }

        var colorPixels = 0
        let totalPixels = side * side
        for idx in 0..<totalPixels {
            let offset = idx * 4
            let r = rgba[offset]
            let g = rgba[offset + 1]
            let b = rgba[offset + 2]
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            if maxC &- minC > chromaThreshold {
                colorPixels += 1
            }
        }
        return Double(colorPixels) / Double(totalPixels)
    }

    public static func classify(
        _ image: CGImage,
        sampleSize: Int = defaultSampleSize,
        chromaThreshold: UInt8 = defaultChromaThreshold,
        colorRatioThreshold: Double = defaultColorRatioThreshold
    ) -> PageColorType {
        let ratio = colorPixelRatio(of: image, sampleSize: sampleSize, chromaThreshold: chromaThreshold)
        return ratio >= colorRatioThreshold ? .color : .grayscale
    }
}

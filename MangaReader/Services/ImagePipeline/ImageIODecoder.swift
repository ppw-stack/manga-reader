import Foundation
import CoreGraphics
import ImageIO

public struct ImagePixelDimensions: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// 宽图跨页自动独占判定 (SPEC §6)：width > height 时单页居中独占
    public var isWideSpread: Bool {
        width > height
    }

    /// 超长条漫判定 (SPEC §7.2)：超过安全阈值需后台切片规避 Metal 16,384 px 纹理上限
    public func requiresWebtoonSlicing(threshold: Int = 4096) -> Bool {
        height > threshold
    }
}

/// ImageIO 下采样解码器（防 OOM 红线：SPEC §7.1）
/// 严禁直接全量解码超大扫描图；统一使用 CGImageSourceCreateThumbnailAtIndex + autoreleasepool。
public enum ImageIODecoder {
    /// 零解码读取原始像素宽高
    public static func readPixelDimensions(from data: Data) -> ImagePixelDimensions? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return ImagePixelDimensions(width: w, height: h)
    }

    /// 按屏幕物理长边 × 1.5 下采样并在后台线程立即解码
    public static func downsample(
        data: Data,
        maxPixelSize: Int
    ) -> CGImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
        }
    }

    public static func downsample(
        url: URL,
        maxPixelSize: Int
    ) -> CGImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
        }
    }

    /// 计算屏幕物理长边 × 1.5 的目标下采样像素上限
    public static func recommendedMaxPixelSize(screenLongestPoints: CGFloat, screenScale: CGFloat) -> Int {
        Int((screenLongestPoints * screenScale * 1.5).rounded())
    }
}

import Foundation
import CoreGraphics

/// 自动去白边检测与裁切器 (SPEC §2.1 & §5.2)
/// 通过像素亮度阈值扫描四边白边区域，支持可配置容差 (0.02...0.25)，包裹 autoreleasepool 防止峰值内存暴涨。
public enum BorderCropDetector {
    /// 检测内容包围盒（像素坐标，左上角为原点）
    public static func detectContentRect(in image: CGImage, tolerance: Double = 0.08) -> CGRect {
        let width = image.width
        let height = image.height
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        guard width > 16, height > 16 else { return fullRect }

        // 下采样到最多 320px 宽做快速亮度扫描，避免对 4K 图逐像素分配大缓冲
        let sampleScale = min(1.0, 320.0 / Double(width))
        let sw = max(8, Int((Double(width) * sampleScale).rounded()))
        let sh = max(8, Int((Double(height) * sampleScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 255, count: sw * sh)
        let rendered = pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: sw,
                      height: sh,
                      bitsPerComponent: 8,
                      bytesPerRow: sw,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            return true
        }
        guard rendered else { return fullRect }

        // 亮度阈值：容差越大，允许越多浅灰扫描边被视作白边
        let clampedTolerance = min(max(tolerance, 0.02), 0.25)
        let whiteThreshold = UInt8(max(180, Int((1.0 - clampedTolerance) * 255.0)))

        func rowHasContent(_ y: Int) -> Bool {
            let offset = y * sw
            var darkCount = 0
            let minDarkPixels = max(1, sw / 80)
            for x in 0..<sw {
                if pixels[offset + x] < whiteThreshold {
                    darkCount += 1
                    if darkCount >= minDarkPixels { return true }
                }
            }
            return false
        }

        func colHasContent(_ x: Int, yRange: ClosedRange<Int>) -> Bool {
            var darkCount = 0
            let minDarkPixels = max(1, (yRange.upperBound - yRange.lowerBound + 1) / 80)
            for y in yRange {
                if pixels[y * sw + x] < whiteThreshold {
                    darkCount += 1
                    if darkCount >= minDarkPixels { return true }
                }
            }
            return false
        }

        var top = 0
        while top < sh && !rowHasContent(top) { top += 1 }
        var bottom = sh - 1
        while bottom > top && !rowHasContent(bottom) { bottom -= 1 }
        guard top < bottom else { return fullRect }

        var left = 0
        while left < sw && !colHasContent(left, yRange: top...bottom) { left += 1 }
        var right = sw - 1
        while right > left && !colHasContent(right, yRange: top...bottom) { right -= 1 }
        guard left < right else { return fullRect }

        // 映射回原图像素坐标
        let invScaleX = Double(width) / Double(sw)
        let invScaleY = Double(height) / Double(sh)
        let rx = max(0, Int(floor(Double(left) * invScaleX)))
        let ry = max(0, Int(floor(Double(top) * invScaleY)))
        let rw = min(width - rx, Int(ceil(Double(right - left + 1) * invScaleX)))
        let rh = min(height - ry, Int(ceil(Double(bottom - top + 1) * invScaleY)))

        // 避免过度裁切（内容面积小于原图 20% 时回退原图）
        guard rw > width / 5, rh > height / 5 else { return fullRect }
        return CGRect(x: rx, y: ry, width: rw, height: rh)
    }

    public static func cropBorders(from image: CGImage, tolerance: Double = 0.08) -> CGImage {
        autoreleasepool {
            let rect = detectContentRect(in: image, tolerance: tolerance)
            let fullRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard rect != fullRect, let cropped = image.cropping(to: rect) else {
                return image
            }
            return cropped
        }
    }
}

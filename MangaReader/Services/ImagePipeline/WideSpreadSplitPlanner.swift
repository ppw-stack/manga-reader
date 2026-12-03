import Foundation
import CoreGraphics

public enum DisplayPageHalf: String, Sendable, Equatable, Hashable {
    case full
    case left
    case right

    public var badgeText: String? {
        switch self {
        case .full: return nil
        case .right: return "右半页"
        case .left: return "左半页"
        }
    }
}

public struct DisplayPage: Sendable, Equatable, Hashable, Identifiable {
    public let physicalPage: Int // 1-based 物理页码
    public let half: DisplayPageHalf

    public var id: String { "\(physicalPage)_\(half.rawValue)" }

    public init(physicalPage: Int, half: DisplayPageHalf = .full) {
        self.physicalPage = physicalPage
        self.half = half
    }
}

/// 竖屏宽图跨页自动拆页规划器 (SPEC v1.2 §2.1)
/// 仅对已解码 CGImage 做区域裁剪 (cropping)，严禁重复解码占满内存；进度始终映射回物理页码。
public enum WideSpreadSplitPlanner {
    public static let wideAspectRatioThreshold: Double = 1.15

    public static func isWideSpread(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        return Double(width) / Double(height) >= wideAspectRatioThreshold
    }

    public static func buildDisplayPages(
        totalPages: Int,
        widePages: Set<Int>,
        direction: ReadingDirection,
        autoSplitEnabled: Bool
    ) -> [DisplayPage] {
        guard totalPages > 0 else { return [] }
        var result: [DisplayPage] = []
        result.reserveCapacity(totalPages + widePages.count)

        for page in 1...totalPages {
            if autoSplitEnabled && widePages.contains(page) {
                if direction == .rtl {
                    // 日漫右翻：先右半页，再左半页
                    result.append(DisplayPage(physicalPage: page, half: .right))
                    result.append(DisplayPage(physicalPage: page, half: .left))
                } else {
                    // 美漫/国漫左翻：先左半页，再右半页
                    result.append(DisplayPage(physicalPage: page, half: .left))
                    result.append(DisplayPage(physicalPage: page, half: .right))
                }
            } else {
                result.append(DisplayPage(physicalPage: page, half: .full))
            }
        }
        return result
    }

    public static func firstDisplayIndex(forPhysicalPage physicalPage: Int, in pages: [DisplayPage]) -> Int {
        pages.firstIndex(where: { $0.physicalPage == physicalPage }) ?? 0
    }

    /// 零拷贝区域裁剪出左/右半页（基于已有 CGImage）
    public static func cropHalf(from image: CGImage, half: DisplayPageHalf) -> CGImage {
        switch half {
        case .full:
            return image
        case .left:
            let halfW = max(1, image.width / 2)
            let rect = CGRect(x: 0, y: 0, width: halfW, height: image.height)
            return image.cropping(to: rect) ?? image
        case .right:
            let leftW = image.width / 2
            let rightW = max(1, image.width - leftW)
            let rect = CGRect(x: leftW, y: 0, width: rightW, height: image.height)
            return image.cropping(to: rect) ?? image
        }
    }
}

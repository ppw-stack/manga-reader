import Foundation
import CoreGraphics

private final class CachedCGImageBox: NSObject {
    let image: CGImage
    let costBytes: Int

    init(image: CGImage) {
        self.image = image
        self.costBytes = image.bytesPerRow * image.height
    }
}

/// 基于 150 MB 内存上限的 NSCache 滑动窗口预加载器 (SPEC §7.1)
/// 默认预加载当前页前后 [-1, +3] 页。
public final class PagePreloadCache: @unchecked Sendable {
    public static let defaultMemoryLimitBytes = 150 * 1024 * 1024

    private let cache = NSCache<NSString, CachedCGImageBox>()
    private let queue = DispatchQueue(label: "com.mangareader.pagepreload", qos: .userInitiated, attributes: .concurrent)

    public init(memoryLimitBytes: Int = defaultMemoryLimitBytes) {
        cache.totalCostLimit = memoryLimitBytes
    }

    public func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    public func store(_ image: CGImage, forKey key: String) {
        let box = CachedCGImageBox(image: image)
        cache.setObject(box, forKey: key as NSString, cost: box.costBytes)
    }

    public func removeAll() {
        cache.removeAllObjects()
    }

    /// 计算当前页前后 [-1, +3] 的滑动预加载窗口（0-based）
    public static func preloadIndices(around currentIndex: Int, totalPages: Int) -> [Int] {
        guard totalPages > 0 else { return [] }
        let start = max(0, currentIndex - 1)
        let end = min(totalPages - 1, currentIndex + 3)
        guard start <= end else { return [] }
        return Array(start...end)
    }

    public func preloadWindow(
        around currentIndex: Int,
        totalPages: Int,
        keyBuilder: @escaping @Sendable (Int) -> String,
        loader: @escaping @Sendable (Int) -> CGImage?
    ) {
        let indices = Self.preloadIndices(around: currentIndex, totalPages: totalPages)
        for idx in indices {
            let key = keyBuilder(idx)
            if image(forKey: key) != nil { continue }
            queue.async { [weak self] in
                guard let self else { return }
                if self.image(forKey: key) != nil { return }
                if let decoded = autoreleasepool(invoking: { loader(idx) }) {
                    self.store(decoded, forKey: key)
                }
            }
        }
    }
}

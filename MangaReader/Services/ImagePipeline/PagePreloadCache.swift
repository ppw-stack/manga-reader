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

    /// 计算当前页前后 [-1, +3] 的滑动预加载窗口（0-based，升序）
    public static func preloadIndices(around currentIndex: Int, totalPages: Int) -> [Int] {
        guard totalPages > 0 else { return [] }
        let start = max(0, currentIndex - 1)
        let end = min(totalPages - 1, currentIndex + 3)
        guard start <= end else { return [] }
        return Array(start...end)
    }

    /// 按阅读翻页优先级返回待预加载的 0-based 页索引（不包含当前页）：
    /// 优先预加载接下来的 [+1, +2, +3]，最后加载上一页 [-1]。
    public static func prioritizedPreloadIndices(
        around currentIndex: Int,
        totalPages: Int,
        ahead: Int = 3,
        behind: Int = 1
    ) -> [Int] {
        guard totalPages > 0 else { return [] }
        var result: [Int] = []
        if ahead > 0 {
            for offset in 1...ahead {
                let idx = currentIndex + offset
                if idx >= 0 && idx < totalPages {
                    result.append(idx)
                }
            }
        }
        if behind > 0 {
            for offset in 1...behind {
                let idx = currentIndex - offset
                if idx >= 0 && idx < totalPages {
                    result.append(idx)
                }
            }
        }
        return result
    }

    /// 计算 AI 超分两阶段推理页码（1-based）：
    /// - `visible`: 当前可见页（高优先级，显示推理进度）
    /// - `prefetch`: 后续 `lookahead` 页（默认 +1, +2，低优先级后台静默预推理）
    public static func aiPreInferencePages(
        visiblePages: [Int],
        totalPages: Int,
        lookahead: Int = 2
    ) -> (visible: [Int], prefetch: [Int]) {
        guard totalPages > 0, !visiblePages.isEmpty else { return ([], []) }
        let validVisible = visiblePages.filter { $0 >= 1 && $0 <= totalPages }
        let visibleSet = Set(validVisible)
        let maxVisible = validVisible.max() ?? 1
        var prefetch: [Int] = []
        if lookahead > 0 {
            for offset in 1...lookahead {
                let nextPage = maxVisible + offset
                if nextPage <= totalPages && !visibleSet.contains(nextPage) {
                    prefetch.append(nextPage)
                }
            }
        }
        return (validVisible, prefetch)
    }

    /// 返回超出滑动保留窗口 [currentPage - keepBehind, currentPage + keepAhead] 的 1-based 页码，供内存淘汰
    public static func evictablePages(
        existingPages: some Sequence<Int>,
        around currentPage: Int,
        keepBehind: Int,
        keepAhead: Int
    ) -> [Int] {
        let minKeep = currentPage - keepBehind
        let maxKeep = currentPage + keepAhead
        return existingPages.filter { $0 < minKeep || $0 > maxKeep }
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

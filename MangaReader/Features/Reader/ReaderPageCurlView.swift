import SwiftUI
#if canImport(UIKit)
import UIKit

/// 拟真卷页翻页动画画布 (SPEC v1.2 §2.3)
/// 底层桥接 UIPageViewController(transitionStyle: .pageCurl)，完整适配日漫 RTL 方向与内存缓存零卡顿翻页。
@MainActor
struct ReaderPageCurlView: UIViewControllerRepresentable {
    let totalCount: Int
    let currentIndex: Int
    let isRTL: Bool
    let isTouchLocked: Bool
    var isAICompareAllowed: Bool = false
    let backgroundColor: UIColor
    let imageRevision: Int
    let imageProvider: (Int) -> UIImage?
    var onRequestPageDecode: ((Int) -> Void)? = nil
    var onAICompareChanged: ((Bool) -> Void)? = nil
    let onIndexChanged: (Int) -> Void
    let onSingleTapNormalized: (CGPoint) -> Void
    var onReachedEndOfVolume: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)]
        )
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = backgroundColor
        controller.isDoubleSided = false

        // 彻底禁用 UIPageViewController 内置 UITapGestureRecognizer，仅保留 UIPanGestureRecognizer 拖拽卷页，
        // 避免点击屏幕时与热区/HUD 呼出冲突导致卷页阴影遮罩卡死。
        for gesture in controller.gestureRecognizers where gesture is UITapGestureRecognizer {
            gesture.isEnabled = false
        }

        let aiCompareLongPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleAICompareLongPress(_:))
        )
        aiCompareLongPress.minimumPressDuration = 0.25
        aiCompareLongPress.allowableMovement = 16
        aiCompareLongPress.isEnabled = isAICompareAllowed && !isTouchLocked
        controller.view.addGestureRecognizer(aiCompareLongPress)
        context.coordinator.aiCompareRecognizer = aiCompareLongPress

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.require(toFail: aiCompareLongPress)
        controller.view.addGestureRecognizer(tap)

        let initialVC = context.coordinator.makePageController(for: currentIndex)
        controller.setViewControllers([initialVC], direction: .forward, animated: false)
        context.coordinator.displayedIndex = currentIndex
        context.coordinator.lastImageRevision = imageRevision
        return controller
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        uiViewController.view.backgroundColor = backgroundColor

        // 始终禁用内置点击手势，仅按防误触状态控制内置拖拽卷页手势
        for gesture in uiViewController.gestureRecognizers {
            if gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
            } else {
                gesture.isEnabled = !isTouchLocked
            }
        }
        context.coordinator.aiCompareRecognizer?.isEnabled = isAICompareAllowed && !isTouchLocked

        let safeTarget = max(0, min(currentIndex, max(0, totalCount - 1)))
        if context.coordinator.displayedIndex != safeTarget {
            let goingForward: Bool
            if isRTL {
                goingForward = safeTarget < context.coordinator.displayedIndex
            } else {
                goingForward = safeTarget > context.coordinator.displayedIndex
            }
            let targetVC = context.coordinator.makePageController(for: safeTarget)
            let isAdjacentTurn = abs(safeTarget - context.coordinator.displayedIndex) == 1
            let shouldAnimate = isAdjacentTurn && !context.coordinator.isTransitioning
            context.coordinator.displayedIndex = safeTarget
            context.coordinator.lastImageRevision = imageRevision
            context.coordinator.isTransitioning = shouldAnimate
            uiViewController.setViewControllers(
                [targetVC],
                direction: goingForward ? .forward : .reverse,
                animated: shouldAnimate
            ) { _ in
                context.coordinator.isTransitioning = false
            }
        } else if let currentVC = uiViewController.viewControllers?.first as? CurlSinglePageViewController {
            let needsImageFill = !currentVC.hasImage
            if context.coordinator.lastImageRevision != imageRevision || needsImageFill {
                context.coordinator.lastImageRevision = imageRevision
                let resolved = imageProvider(safeTarget)
                if resolved != nil || !needsImageFill {
                    currentVC.updateImage(resolved, backgroundColor: backgroundColor)
                } else {
                    onRequestPageDecode?(safeTarget)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: ReaderPageCurlView
        weak var aiCompareRecognizer: UILongPressGestureRecognizer?
        var displayedIndex: Int = 0
        var lastImageRevision: Int = 0
        var isTransitioning: Bool = false
        var lastEndSwitchTriggerAt: Date = .distantPast

        init(_ parent: ReaderPageCurlView) {
            self.parent = parent
        }

        func makePageController(for index: Int) -> CurlSinglePageViewController {
            let img = parent.imageProvider(index)
            if img == nil {
                parent.onRequestPageDecode?(index)
            }
            let vc = CurlSinglePageViewController(
                pageIndex: index,
                image: img,
                backgroundColor: parent.backgroundColor
            )
            return vc
        }

        private func notifyEndOfVolumeIfNeeded() {
            let now = Date()
            guard now.timeIntervalSince(lastEndSwitchTriggerAt) > 1.2 else { return }
            lastEndSwitchTriggerAt = now
            DispatchQueue.main.async { [weak self] in
                self?.parent.onReachedEndOfVolume?()
            }
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? CurlSinglePageViewController else { return nil }
            let nextIndex = parent.isRTL ? (vc.pageIndex + 1) : (vc.pageIndex - 1)
            if nextIndex >= parent.totalCount {
                if parent.isRTL { notifyEndOfVolumeIfNeeded() }
                return nil
            }
            guard nextIndex >= 0 else { return nil }
            return makePageController(for: nextIndex)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? CurlSinglePageViewController else { return nil }
            let nextIndex = parent.isRTL ? (vc.pageIndex - 1) : (vc.pageIndex + 1)
            if nextIndex >= parent.totalCount {
                if !parent.isRTL { notifyEndOfVolumeIfNeeded() }
                return nil
            }
            guard nextIndex >= 0 else { return nil }
            return makePageController(for: nextIndex)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            isTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            isTransitioning = false
            guard completed,
                  let currentVC = pageViewController.viewControllers?.first as? CurlSinglePageViewController else {
                return
            }
            if !currentVC.hasImage, let resolved = parent.imageProvider(currentVC.pageIndex) {
                currentVC.updateImage(resolved, backgroundColor: parent.backgroundColor)
            }
            displayedIndex = currentVC.pageIndex
            parent.onIndexChanged(currentVC.pageIndex)
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard !parent.isTouchLocked,
                  !isTransitioning,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else {
                return
            }
            let pt = recognizer.location(in: view)
            let normalized = CGPoint(
                x: min(max(pt.x / view.bounds.width, 0), 1),
                y: min(max(pt.y / view.bounds.height, 0), 1)
            )
            // 统一交由 3×3 九宫格热区仲裁（左右点击平滑卷页、中央呼出/收起 HUD）
            parent.onSingleTapNormalized(normalized)
        }

        @objc func handleAICompareLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard parent.isAICompareAllowed, !parent.isTouchLocked else {
                parent.onAICompareChanged?(false)
                return
            }
            switch recognizer.state {
            case .began:
                parent.onAICompareChanged?(true)
            case .ended, .cancelled, .failed:
                parent.onAICompareChanged?(false)
            default:
                break
            }
        }
    }
}

@MainActor
final class CurlSinglePageViewController: UIViewController {
    let pageIndex: Int
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var canvasBackgroundColor: UIColor

    var hasImage: Bool { imageView.image != nil }

    init(pageIndex: Int, image: UIImage?, backgroundColor: UIColor) {
        self.pageIndex = pageIndex
        self.canvasBackgroundColor = backgroundColor
        super.init(nibName: nil, bundle: nil)
        // 注意：绝不在 init 中提前访问 self.view（否则会在 image 赋值前触发 viewDidLoad 导致 spinner 永久旋转）
        imageView.image = image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = canvasBackgroundColor
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)

        spinner.color = .lightGray
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        if imageView.image == nil {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    func updateImage(_ image: UIImage?, backgroundColor: UIColor) {
        canvasBackgroundColor = backgroundColor
        if isViewLoaded {
            view.backgroundColor = backgroundColor
        }
        imageView.image = image
        if image != nil {
            spinner.stopAnimating()
        } else {
            spinner.startAnimating()
        }
    }
}
#endif

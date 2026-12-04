import SwiftUI
#if canImport(UIKit)
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// 底层桥接 UIScrollView 的 60fps 漫画单页画布 (SPEC §2.1 & v1.3 §2.1)
/// 支持：Aspect Fit 居中防裁切、双指捏合缩放 (1x-4x) + 磁吸 1.0x、双击 1.0x <-> 2.2x、
/// 放大态热区平移与边缘超拖 >48pt 翻页、VisionKit 实况文本。
@MainActor
struct ReaderZoomablePageView: UIViewRepresentable {
    let image: UIImage
    let isLiveTextEnabled: Bool
    let isTouchLocked: Bool
    var isAICompareAllowed: Bool = false
    let onSingleTapNormalized: (CGPoint) -> Void
    let onZoomChanged: ((CGFloat) -> Void)?
    var onZoomSnapToOne: (() -> Void)? = nil
    /// 放大态触边后继续过度拖动 > 48pt 触发翻页；参数为拖拽方向（正值向右拖，负值向左拖）
    var onEdgeOverdragPageTurn: ((CGFloat) -> Void)? = nil
    /// 原生 UIKit 长按 0.25s 按住对比原图回调（避免 SwiftUI 外层手势被 UIScrollView 拦截）
    var onAICompareChanged: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.backgroundColor = .clear
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        let aiCompareLongPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleAICompareLongPress(_:))
        )
        aiCompareLongPress.minimumPressDuration = 0.25
        aiCompareLongPress.allowableMovement = 16
        aiCompareLongPress.isEnabled = isAICompareAllowed && !isTouchLocked && !isLiveTextEnabled
        scrollView.addGestureRecognizer(aiCompareLongPress)
        context.coordinator.aiCompareRecognizer = aiCompareLongPress

        #if canImport(VisionKit)
        if ImageAnalyzer.isSupported {
            let interaction = ImageAnalysisInteraction()
            interaction.preferredInteractionTypes = []
            imageView.addInteraction(interaction)
            context.coordinator.liveTextInteraction = interaction
        }
        #endif

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.isTouchLocked = isTouchLocked
        context.coordinator.isAICompareAllowed = isAICompareAllowed
        context.coordinator.onSingleTapNormalized = onSingleTapNormalized
        context.coordinator.onZoomChanged = onZoomChanged
        context.coordinator.onZoomSnapToOne = onZoomSnapToOne
        context.coordinator.onEdgeOverdragPageTurn = onEdgeOverdragPageTurn
        context.coordinator.onAICompareChanged = onAICompareChanged
        context.coordinator.aiCompareRecognizer?.isEnabled = isAICompareAllowed && !isTouchLocked && !isLiveTextEnabled

        let imageChanged = context.coordinator.imageView?.image !== image
        if imageChanged {
            context.coordinator.imageView?.image = image
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
                onZoomChanged?(1.0)
            }
        }

        #if canImport(VisionKit)
        if ImageAnalyzer.isSupported, let interaction = context.coordinator.liveTextInteraction {
            if !isLiveTextEnabled {
                interaction.analysis = nil
                interaction.preferredInteractionTypes = []
            } else {
                interaction.preferredInteractionTypes = .textSelection
                if imageChanged || interaction.analysis == nil {
                    let targetImage = image
                    Task {
                        let config = ImageAnalyzer.Configuration([.text])
                        if let analysis = try? await context.coordinator.analyzer.analyze(targetImage, configuration: config) {
                            await MainActor.run {
                                interaction.analysis = analysis
                            }
                        }
                    }
                }
            }
        }
        #endif
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isTouchLocked: isTouchLocked,
            isAICompareAllowed: isAICompareAllowed,
            onSingleTapNormalized: onSingleTapNormalized,
            onZoomChanged: onZoomChanged,
            onZoomSnapToOne: onZoomSnapToOne,
            onEdgeOverdragPageTurn: onEdgeOverdragPageTurn,
            onAICompareChanged: onAICompareChanged
        )
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        weak var aiCompareRecognizer: UILongPressGestureRecognizer?
        var isTouchLocked: Bool
        var isAICompareAllowed: Bool
        var onSingleTapNormalized: (CGPoint) -> Void
        var onZoomChanged: ((CGFloat) -> Void)?
        var onZoomSnapToOne: (() -> Void)?
        var onEdgeOverdragPageTurn: ((CGFloat) -> Void)?
        var onAICompareChanged: ((Bool) -> Void)?

        #if canImport(VisionKit)
        let analyzer = ImageAnalyzer()
        var liveTextInteraction: ImageAnalysisInteraction?
        #endif

        init(
            isTouchLocked: Bool,
            isAICompareAllowed: Bool,
            onSingleTapNormalized: @escaping (CGPoint) -> Void,
            onZoomChanged: ((CGFloat) -> Void)?,
            onZoomSnapToOne: (() -> Void)?,
            onEdgeOverdragPageTurn: ((CGFloat) -> Void)?,
            onAICompareChanged: ((Bool) -> Void)?
        ) {
            self.isTouchLocked = isTouchLocked
            self.isAICompareAllowed = isAICompareAllowed
            self.onSingleTapNormalized = onSingleTapNormalized
            self.onZoomChanged = onZoomChanged
            self.onZoomSnapToOne = onZoomSnapToOne
            self.onEdgeOverdragPageTurn = onEdgeOverdragPageTurn
            self.onAICompareChanged = onAICompareChanged
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomChanged?(scrollView.zoomScale)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            let snapped = ReaderGestureArbitrator.snappedZoomScale(for: scale)
            if snapped.didSnap {
                scrollView.setZoomScale(snapped.scale, animated: true)
                onZoomChanged?(snapped.scale)
                onZoomSnapToOne?()
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !isTouchLocked, ReaderGestureArbitrator.isZoomed(scrollView.zoomScale) else { return }
            let maxOffsetX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
            let overdragLeading = -scrollView.contentOffset.x
            let overdragTrailing = scrollView.contentOffset.x - maxOffsetX

            if ReaderGestureArbitrator.shouldTurnPageOnZoomedOverdrag(
                overdragDistance: overdragLeading,
                isAtEdge: overdragLeading > 0
            ) {
                // 手指向右拉过左边界
                onEdgeOverdragPageTurn?(overdragLeading)
            } else if ReaderGestureArbitrator.shouldTurnPageOnZoomedOverdrag(
                overdragDistance: overdragTrailing,
                isAtEdge: overdragTrailing > 0
            ) {
                // 手指向左拉过右边界
                onEdgeOverdragPageTurn?(-overdragTrailing)
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard !isTouchLocked, let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
                onZoomChanged?(1.0)
                onZoomSnapToOne?()
            } else {
                let point = recognizer.location(in: imageView)
                let targetScale = ReaderGestureArbitrator.doubleTapZoomScale
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let zoomRect = CGRect(
                    x: point.x - width / 2,
                    y: point.y - height / 2,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard !isTouchLocked, let scrollView else { return }
            let location = recognizer.location(in: scrollView)
            let w = max(1, scrollView.bounds.width)
            let h = max(1, scrollView.bounds.height)
            let normalized = CGPoint(x: location.x / w, y: location.y / h)

            // 缩放态边缘点击优先平移画布，防误翻页 (SPEC v1.3 §2.1.1)
            switch ReaderGestureArbitrator.resolveTapBehavior(
                zoomScale: scrollView.zoomScale,
                normalizedX: normalized.x,
                viewportWidth: w
            ) {
            case .panToward(let dx):
                let maxOffsetX = max(0, scrollView.contentSize.width - w)
                let currentX = scrollView.contentOffset.x
                let targetX = min(max(currentX + dx, 0), maxOffsetX)
                if abs(targetX - currentX) > 4 {
                    scrollView.setContentOffset(CGPoint(x: targetX, y: scrollView.contentOffset.y), animated: true)
                    return
                }
                // 已抵达边界时交由常规逻辑处理
                onSingleTapNormalized(normalized)
            case .normalTapZone:
                onSingleTapNormalized(normalized)
            }
        }

        @objc func handleAICompareLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard isAICompareAllowed, !isTouchLocked else {
                onAICompareChanged?(false)
                return
            }
            switch recognizer.state {
            case .began:
                onAICompareChanged?(true)
            case .ended, .cancelled, .failed:
                onAICompareChanged?(false)
            default:
                break
            }
        }
    }
}
#endif

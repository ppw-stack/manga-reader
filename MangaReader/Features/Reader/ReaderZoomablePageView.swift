import SwiftUI
#if canImport(UIKit)
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// 底层桥接 UIScrollView 的 60fps 漫画单页画布 (SPEC §2.1 & §5.2)
/// 支持：Aspect Fit 居中防裁切、双指捏合缩放 (1x-4x)、双击局部放大/还原、单击热区坐标回传、VisionKit 实况文本。
@MainActor
struct ReaderZoomablePageView: UIViewRepresentable {
    let image: UIImage
    let isLiveTextEnabled: Bool
    let isTouchLocked: Bool
    let onSingleTapNormalized: (CGPoint) -> Void
    let onZoomChanged: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.bouncesZoom = true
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
        context.coordinator.onSingleTapNormalized = onSingleTapNormalized
        context.coordinator.onZoomChanged = onZoomChanged

        let imageChanged = context.coordinator.imageView?.image !== image
        if imageChanged {
            context.coordinator.imageView?.image = image
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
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
            onSingleTapNormalized: onSingleTapNormalized,
            onZoomChanged: onZoomChanged
        )
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var isTouchLocked: Bool
        var onSingleTapNormalized: (CGPoint) -> Void
        var onZoomChanged: ((CGFloat) -> Void)?

        #if canImport(VisionKit)
        let analyzer = ImageAnalyzer()
        var liveTextInteraction: ImageAnalysisInteraction?
        #endif

        init(
            isTouchLocked: Bool,
            onSingleTapNormalized: @escaping (CGPoint) -> Void,
            onZoomChanged: ((CGFloat) -> Void)?
        ) {
            self.isTouchLocked = isTouchLocked
            self.onSingleTapNormalized = onSingleTapNormalized
            self.onZoomChanged = onZoomChanged
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomChanged?(scrollView.zoomScale)
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard !isTouchLocked, let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let targetScale: CGFloat = 2.2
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
            onSingleTapNormalized(normalized)
        }
    }
}
#endif

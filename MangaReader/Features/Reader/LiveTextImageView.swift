import SwiftUI
#if canImport(UIKit) && canImport(VisionKit)
import UIKit
import VisionKit

/// iOS 原生 VisionKit 实况文本 (Live Text) + Apple 系统翻译视图 (SPEC §1 & §2.1)
/// 零云端 API 持续成本，支持长按漫画对白框直接取词、复制与调用系统翻译。
@MainActor
struct LiveTextImageView: UIViewRepresentable {
    let image: UIImage
    let isLiveTextEnabled: Bool

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.backgroundColor = .clear

        if ImageAnalyzer.isSupported {
            let interaction = ImageAnalysisInteraction()
            interaction.preferredInteractionTypes = .textSelection
            imageView.addInteraction(interaction)
            context.coordinator.interaction = interaction
        }
        return imageView
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        let imageChanged = (uiView.image !== image)
        uiView.image = image

        guard ImageAnalyzer.isSupported, let interaction = context.coordinator.interaction else { return }

        if !isLiveTextEnabled {
            interaction.analysis = nil
            interaction.preferredInteractionTypes = []
            return
        }

        interaction.preferredInteractionTypes = .textSelection
        if imageChanged || interaction.analysis == nil {
            let currentImage = image
            Task {
                let config = ImageAnalyzer.Configuration([.text])
                if let analysis = try? await context.coordinator.analyzer.analyze(currentImage, configuration: config) {
                    await MainActor.run {
                        interaction.analysis = analysis
                    }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator {
        let analyzer = ImageAnalyzer()
        var interaction: ImageAnalysisInteraction?
    }
}
#endif

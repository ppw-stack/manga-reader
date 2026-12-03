import SwiftUI
#if canImport(UIKit)
import UIKit

/// 长按 0.35s 触发的 2.2x 圆形局部放大镜（Loupe，SPEC v1.3 §2.1.3）
/// 自动向指尖上方偏移，避免手指遮挡，松手即消。
struct ReaderLoupeOverlayView: View {
    let image: UIImage
    /// 触点在画布中的坐标（pt）
    let touchPoint: CGPoint
    /// 画布容器尺寸（pt）
    let canvasSize: CGSize
    let magnification: CGFloat = 2.2
    let diameter: CGFloat = 136

    var body: some View {
        let loupeCenter = resolvedLoupeCenter()

        ZStack {
            Canvas { context, size in
                let fittedRect = aspectFitRect(imageSize: image.size, in: canvasSize)
                guard fittedRect.width > 1, fittedRect.height > 1 else { return }

                // 将画布坐标映射到缩放后的图像坐标
                let drawSize = CGSize(
                    width: fittedRect.width * magnification,
                    height: fittedRect.height * magnification
                )
                let relX = (touchPoint.x - fittedRect.minX) * magnification
                let relY = (touchPoint.y - fittedRect.minY) * magnification
                let origin = CGPoint(
                    x: size.width / 2 - relX,
                    y: size.height / 2 - relY
                )

                context.draw(
                    Image(uiImage: image),
                    in: CGRect(origin: origin, size: drawSize)
                )
            }
            .frame(width: diameter, height: diameter)
            .background(Color.black)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .strokeBorder(.white.opacity(0.85), lineWidth: 2)
            )
            .overlay(
                // 中心微弱十字准星辅助看清日语假名/拟声词
                Circle()
                    .fill(.white.opacity(0.35))
                    .frame(width: 4, height: 4)
            )
            .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
            .position(loupeCenter)
        }
        .allowsHitTesting(false)
    }

    private func resolvedLoupeCenter() -> CGPoint {
        let radius = diameter / 2
        let verticalOffset: CGFloat = 92
        let preferredY = touchPoint.y - verticalOffset
        // 若靠近顶部安全区，则自动翻转至指尖下方
        let y: CGFloat = preferredY < (radius + 24)
            ? min(canvasSize.height - radius - 24, touchPoint.y + verticalOffset)
            : preferredY
        let x = min(max(touchPoint.x, radius + 12), max(radius + 12, canvasSize.width - radius - 12))
        return CGPoint(x: x, y: y)
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return .zero
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (container.width - w) / 2,
            y: (container.height - h) / 2,
            width: w,
            height: h
        )
    }
}
#endif

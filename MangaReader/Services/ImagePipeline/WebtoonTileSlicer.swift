import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public struct WebtoonSliceDescriptor: Sendable, Equatable, Identifiable {
    public let id: Int
    public let url: URL
    public let width: Int
    public let height: Int

    public init(id: Int, url: URL, width: Int, height: Int) {
        self.id = id
        self.url = url
        self.width = width
        self.height = height
    }
}

/// 超长条漫分片切片器 (SPEC §7.2)
/// 规避 Metal 16,384 px 纹理硬上限，将超长图按 2048 px（或 4096 px）安全高度切片落盘缓存。
public enum WebtoonTileSlicer {
    public static let defaultTileHeight: Int = 2048
    public static let metalTextureLimit: Int = 16384

    public static func sliceIfNeeded(
        image: CGImage,
        tileHeight: Int = defaultTileHeight,
        outputDirectory: URL,
        prefix: String = "tile"
    ) throws -> [WebtoonSliceDescriptor] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let totalWidth = image.width
        let totalHeight = image.height
        let safeTileHeight = max(256, min(tileHeight, 4096))

        var slices: [WebtoonSliceDescriptor] = []
        var yOffset = 0
        var index = 0

        while yOffset < totalHeight {
            let currentHeight = min(safeTileHeight, totalHeight - yOffset)
            let rect = CGRect(x: 0, y: yOffset, width: totalWidth, height: currentHeight)
            let fileURL = outputDirectory.appendingPathComponent("\(prefix)_\(index).png")

            autoreleasepool {
                guard let cropped = image.cropping(to: rect) else { return }
                guard let destination = CGImageDestinationCreateWithURL(
                    fileURL as CFURL,
                    UTType.png.identifier as CFString,
                    1,
                    nil
                ) else {
                    return
                }
                CGImageDestinationAddImage(destination, cropped, nil)
                CGImageDestinationFinalize(destination)
                slices.append(
                    WebtoonSliceDescriptor(
                        id: index,
                        url: fileURL,
                        width: cropped.width,
                        height: cropped.height
                    )
                )
            }

            yOffset += currentHeight
            index += 1
        }

        return slices
    }
}

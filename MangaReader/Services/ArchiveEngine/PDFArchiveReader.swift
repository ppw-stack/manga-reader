import Foundation
import CoreGraphics
import PDFKit

public enum PDFArchiveError: Error, LocalizedError {
    case unableToOpenDocument
    case pageOutOfRange(Int)

    public var errorDescription: String? {
        switch self {
        case .unableToOpenDocument: return "无法打开 PDF 文件"
        case .pageOutOfRange(let page): return "PDF 页码越界 (\(page))"
        }
    }
}

/// 原生 PDFKit 漫画文档读取器（支持按物理像素缩放渲染）
public final class PDFArchiveReader {
    public let fileURL: URL
    private let document: PDFDocument

    public init(url: URL) throws {
        guard let doc = PDFDocument(url: url) else {
            throw PDFArchiveError.unableToOpenDocument
        }
        self.fileURL = url
        self.document = doc
    }

    public var pageCount: Int { document.pageCount }

    public func renderPage(at index: Int, maxPixelSize: CGFloat) throws -> CGImage? {
        guard let page = document.page(at: index) else {
            throw PDFArchiveError.pageOutOfRange(index)
        }
        let pageRect = page.bounds(for: .mediaBox)
        let longestSide = max(pageRect.width, pageRect.height)
        let scale = longestSide > 0 ? min(maxPixelSize / longestSide, 3.0) : 1.0
        let width = max(1, Int((pageRect.width * scale).rounded()))
        let height = max(1, Int((pageRect.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }
}

import Foundation
import PDFKit
import UIKit

/// Rasterises PDFs to page JPEGs and renders flattened export PDFs.
final class PDFProcessingService {
    static let shared = PDFProcessingService()

    /// Cap on the long edge of rasterised page images (plan: 150–200 DPI equivalent).
    private let maxLongEdge: CGFloat = 1600

    private let imageCache = NSCache<NSString, UIImage>()

    // MARK: - Inspection

    func pageCount(of url: URL) -> Int {
        guard let document = PDFDocument(url: url) else { return 0 }
        return document.pageCount
    }

    // MARK: - Rasterisation

    /// Renders each page to a UIImage, long edge capped at `maxLongEdge`.
    func rasterizePages(of url: URL) throws -> [UIImage] {
        guard let document = PDFDocument(url: url) else {
            throw NSError(domain: "PDFProcessing", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not open PDF at \(url.lastPathComponent)"])
        }
        var images: [UIImage] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = bounds.width >= bounds.height
                ? maxLongEdge / bounds.width
                : maxLongEdge / bounds.height
            let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            images.append(page.thumbnail(of: target, for: .mediaBox))
        }
        return images
    }

    // MARK: - Page image persistence

    func saveJPEG(_ image: UIImage, toRelative relativePath: String, quality: CGFloat = 0.85) throws {
        guard let data = image.jpegData(compressionQuality: quality) else {
            throw NSError(domain: "PDFProcessing", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "JPEG encoding failed"])
        }
        try FileStorageManager.shared.write(data, toRelative: relativePath)
    }

    /// Loads a stored page image, cached in memory for canvas scrolling.
    func loadPageImage(relativePath: String) -> UIImage? {
        let key = relativePath as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let url = FileStorageManager.shared.resolve(relativePath)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }

    // MARK: - Flattened export (used by the export pipeline)

    /// Composes base page images with optional annotation overlays into a PDF.
    func renderFlattenedPDF(pages: [(base: UIImage, overlay: UIImage?)]) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { context in
            for page in pages {
                context.beginPage()
                let size = page.base.size
                let scale = min(595 / size.width, 842 / size.height)
                let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
                let origin = CGPoint(x: (595 - drawSize.width) / 2, y: (842 - drawSize.height) / 2)
                page.base.draw(in: CGRect(origin: origin, size: drawSize))
                page.overlay?.draw(in: CGRect(origin: origin, size: drawSize))
            }
        }
    }
}

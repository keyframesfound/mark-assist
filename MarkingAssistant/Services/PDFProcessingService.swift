import Foundation
import ImageIO
import PDFKit
import UIKit

/// Rasterises PDFs to page JPEGs and renders flattened export PDFs.
final class PDFProcessingService {
    static let shared = PDFProcessingService()

    /// Cap on the long edge of rasterised page images (plan: 150–200 DPI equivalent).
    /// The size pages are stored and sent at. Sized for the model payload and
    /// display, not for recognition — a vision API downscales anything bigger.
    static let storedLongEdge: CGFloat = 1600

    /// The page every flattened export PDF is written on. Shared so the
    /// renderer and the page-by-page writer cannot drift apart.
    static let exportPageBounds = CGRect(x: 0, y: 0, width: 595, height: 842)

    /// The size pages are rendered at *for OCR*. Handwriting needs more pixels
    /// per glyph than printed text, but the bigger buffer costs memory on the
    /// oldest iPads, so it steps down on low-RAM hardware. The extra pixels
    /// never touch disk or the network.
    static var ocrLongEdge: CGFloat {
        ProcessInfo.processInfo.physicalMemory >= 6_000_000_000 ? 2400 : 2000
    }

    private let maxLongEdge: CGFloat = storedLongEdge

    /// Decoded page bitmaps, keyed by relative path. `NSCache` is thread-safe,
    /// which is the only reason this type needs no lock: it is touched from the
    /// main thread by `loadPageImage` and from a decode task by `pageImage`.
    private let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // A 1600 px page is ~10 MB decoded. Without a cap a long class pinned
        // every page it had ever scrolled through in memory.
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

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
            // Thumbnailing allocates a page-sized bitmap plus PDFKit scratch.
            // Without a pool per page, a 12-page paper holds all of it until
            // the calling thread drains — the jetsam kill on a 3 GB iPad.
            autoreleasepool {
                guard let page = document.page(at: pageIndex) else { return }
                let bounds = page.bounds(for: .mediaBox)
                let scale: CGFloat = bounds.width >= bounds.height
                    ? maxLongEdge / bounds.width
                    : maxLongEdge / bounds.height
                let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                images.append(page.thumbnail(of: target, for: .mediaBox))
            }
        }
        return images
    }

    /// Renders a single page at `longEdge` (long side). Streaming callers use
    /// this instead of `rasterizePages` so a class's pages are never all in
    /// memory at once.
    func rasterizePage(of url: URL, index: Int, longEdge: CGFloat) -> UIImage? {
        guard let document = PDFDocument(url: url) else { return nil }
        return rasterizePage(in: document, index: index, longEdge: longEdge)
    }

    /// Renders one page of an already-open document.
    ///
    /// A streaming pass opens the PDF once and reuses the document: `PDFDocument`
    /// re-reads the cross-reference table on every init, and import was paying
    /// that once per page. The page itself is still rasterised exactly once
    /// here — this only removes the repeated parse.
    func rasterizePage(in document: PDFDocument, index: Int, longEdge: CGFloat) -> UIImage? {
        guard let page = document.page(at: index) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = longEdge / max(bounds.width, bounds.height)
        let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: target, for: .mediaBox)
    }

    /// Scales an image down so its long edge is at most `longEdge`. Returns the
    /// original when it already fits.
    func downscaled(_ image: UIImage, longEdge: CGFloat) -> UIImage {
        let longSide = max(image.size.width, image.size.height)
        guard longSide > longEdge else { return image }
        let scale = longEdge / longSide
        let size = CGSize(
            width: (image.size.width * scale).rounded(),
            height: (image.size.height * scale).rounded()
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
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
        cache(image, forKey: key)
        return image
    }

    /// Loads a stored page without touching the scroll cache.
    ///
    /// An export walks every page of every paper; putting those bitmaps in the
    /// 256 MB canvas cache would evict the pages the teacher is actually
    /// looking at, and buy nothing — the export never revisits a page.
    func loadPageImageForExport(relativePath: String) -> UIImage? {
        let url = FileStorageManager.shared.resolve(relativePath)
        return UIImage(contentsOfFile: url.path)
    }

    func cachedPageImage(relativePath: String) -> UIImage? {
        imageCache.object(forKey: relativePath as NSString)
    }

    /// Decodes a stored page off the main thread, so the canvas never stalls on
    /// a JPEG decode the first time a page comes into view.
    ///
    /// A cache hit returns immediately. A miss decodes straight to a thumbnail
    /// at most `maxPixelSize` on the long edge through ImageIO, which avoids
    /// materialising the full-size bitmap on the way there.
    nonisolated func pageImage(
        relativePath: String,
        maxPixelSize: CGFloat,
        priority: TaskPriority = .userInitiated
    ) async -> UIImage? {
        if maxPixelSize < Self.storedLongEdge {
            return await thumbnail(relativePath: relativePath, maxPixelSize: maxPixelSize)
        }
        let key = relativePath as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let url = FileStorageManager.shared.resolve(relativePath)
        return await Task.detached(priority: priority) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard
                let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return nil }
            let image = UIImage(cgImage: thumbnail)
            self.cache(image, forKey: key)
            return image
        }.value
    }

    /// Display-sized page bitmaps, keyed by relative path and size bucket.
    ///
    /// Kept out of `imageCache` on purpose: a grid of 120 cards needs 120 small
    /// images, and letting them compete with the full pages for the 256 MB cap
    /// would evict the pages the canvas is scrolling through. A 150 pt card is
    /// ~40 KB decoded, so this cap holds every card in a large class.
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// Thumbnail sizes are rounded UP to this step so a 40 pt and a 44 pt card
    /// share one decode instead of evicting each other.
    private static let thumbnailBucketStep: CGFloat = 100

    private static func thumbnailBucket(for maxPixelSize: CGFloat) -> CGFloat {
        max(thumbnailBucketStep, (maxPixelSize / thumbnailBucketStep).rounded(.up) * thumbnailBucketStep)
    }

    /// A page decoded straight to display size — for grids and cards.
    /// `maxPixelSize` is the long edge in PIXELS (points × display scale).
    ///
    /// A request at or above the stored page size is a full-page request in
    /// disguise, so it goes through `pageImage` and shares that cache.
    nonisolated func thumbnail(relativePath: String, maxPixelSize: CGFloat) async -> UIImage? {
        guard maxPixelSize < Self.storedLongEdge else {
            return await pageImage(relativePath: relativePath, maxPixelSize: maxPixelSize)
        }
        let bucket = Self.thumbnailBucket(for: maxPixelSize)
        let key = "\(relativePath)@\(Int(bucket))" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let url = FileStorageManager.shared.resolve(relativePath)
        return await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: bucket,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard
                let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return nil }
            let image = UIImage(cgImage: thumbnail)
            let cost = Int(image.size.width * image.size.height * 4)
            self.thumbnailCache.setObject(image, forKey: key, cost: cost)
            return image
        }.value
    }

    private func cache(_ image: UIImage, forKey key: NSString) {
        let cost = Int(image.size.width * image.size.height * 4)
        imageCache.setObject(image, forKey: key, cost: cost)
    }

    // MARK: - Flattened export (used by the export pipeline)

}

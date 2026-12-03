import Foundation
import UIKit

/// Renders and caches the cropped page bands the question feed shows.
///
/// A stored page JPEG is 1600 px on its long edge, so a 12% band is only
/// ~190 px tall — fine as a placeholder, soft as the final image. The final
/// crop is therefore rasterised from the source PDF at a higher resolution,
/// cropped in pixel space and downscaled to what the card actually draws.
/// Results land in memory and on disk, so scrolling back to a question is
/// instant instead of a second rasterise.
actor CropImageCache {
    static let shared = CropImageCache()

    struct Source: Hashable {
        let pageID: UUID
        let pageIndex: Int
        let imagePath: String
        let pdfPath: String?

        @MainActor init(page: SubmissionPage) {
            pageID = page.id
            pageIndex = page.pageIndex
            imagePath = page.imageRelativePath
            pdfPath = page.submission?.localPdfRelativePath
        }
    }

    static func pixelWidth(for width: CGFloat, scale: CGFloat) -> Int {
        max(320, Int((width * scale / 100).rounded(.up)) * 100)
    }

    /// Rasterised band density. Enough for handwriting to stay crisp at a
    /// card's real width without carrying a full page per student.
    private static let renderLongEdge: CGFloat = 2600
    private static let memoryBudget = 96 * 1024 * 1024

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = memoryBudget
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private var diskDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuestionCrops", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func image(for source: Source, band: CropBand, pixelWidth: Int) async -> UIImage? {
        let key = cacheKey(for: source, band: band, pixelWidth: pixelWidth)
        if let cached = memory.object(forKey: key as NSString) { return cached }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<UIImage?, Never> { [diskDirectory] in
            let diskURL = diskDirectory.appendingPathComponent("\(key).jpg")
            if let image = UIImage(contentsOfFile: diskURL.path)?.preparingForDisplay() {
                return image
            }
            guard let rendered = Self.rasterise(source: source, band: band, pixelWidth: pixelWidth) else { return nil }
            if let data = rendered.jpegData(compressionQuality: 0.82) {
                try? data.write(to: diskURL, options: .atomic)
            }
            return rendered
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            memory.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        }
        return image
    }

    /// The softer version cut from the stored page JPEG.
    /// Cards draw this first and swap in the rendered crop when it arrives.
    nonisolated func preview(for source: Source, band: CropBand) async -> UIImage? {
        guard let stored = await PDFProcessingService.shared.pageImage(
            relativePath: source.imagePath, maxPixelSize: PDFProcessingService.storedLongEdge
        ), !Task.isCancelled
        else { return nil }
        return Self.cropped(stored, to: band)
    }

    /// Drops the disk copies — the cache is disposable and can grow with a
    /// class's worth of questions.
    func clearDisk() {
        try? FileManager.default.removeItem(at: diskDirectory)
    }

    // MARK: Rendering

    private static func rasterise(source: Source, band: CropBand, pixelWidth: Int) -> UIImage? {
        let raster: UIImage?
        if let pdfPath = source.pdfPath, !pdfPath.isEmpty {
            let url = FileStorageManager.shared.resolve(pdfPath)
            raster = FileManager.default.fileExists(atPath: url.path)
                ? PDFProcessingService.shared.rasterizePage(
                    of: url,
                    index: source.pageIndex,
                    longEdge: renderLongEdge
                )
                : nil
        } else {
            raster = nil
        }
        let pageImage = raster
            ?? PDFProcessingService.shared.loadPageImage(relativePath: source.imagePath)
        guard let pageImage, let cropped = cropped(pageImage, to: band) else { return nil }

        // Trim to the card's real pixel size: a 2600 px page crop is far more
        // than an 700 pt card at 2x needs, and the extra bytes buy nothing.
        let targetWidth = CGFloat(pixelWidth)
        let scale = targetWidth / max(cropped.size.width, 1)
        guard scale < 1 else { return cropped }
        let size = CGSize(
            width: (cropped.size.width * scale).rounded(),
            height: (cropped.size.height * scale).rounded()
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            cropped.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func cropped(_ image: UIImage, to band: CropBand) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let pixelHeight = CGFloat(cgImage.height)
        let top = (CGFloat(band.top) * pixelHeight).rounded(.down)
        let bottom = (CGFloat(band.bottom) * pixelHeight).rounded(.up)
        let rect = CGRect(
            x: 0,
            y: max(top, 0),
            width: CGFloat(cgImage.width),
            height: min(max(bottom - top, 1), pixelHeight - max(top, 0))
        )
        guard let slice = cgImage.cropping(to: rect) else { return nil }
        return UIImage(cgImage: slice, scale: 1, orientation: .up)
    }

    private static func cost(of image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }

    private func cacheKey(for source: Source, band: CropBand, pixelWidth: Int) -> String {
        "\(source.pageID.uuidString)_\(band.top.bitPattern)_\(band.bottom.bitPattern)_\(pixelWidth)"
    }
}

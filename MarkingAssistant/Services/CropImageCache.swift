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

    /// The band at the resolution a card of `width` points draws it at.
    func image(for page: SubmissionPage, band: CropBand, width: CGFloat) async -> UIImage? {
        let key = cacheKey(for: page, band: band, width: width)
        if let cached = memory.object(forKey: key as NSString) { return cached }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<UIImage?, Never> { [diskDirectory] in
            let diskURL = diskDirectory.appendingPathComponent("\(key).jpg")
            if let data = try? Data(contentsOf: diskURL), let image = UIImage(data: data) {
                return image
            }
            guard let rendered = Self.rasterise(page: page, band: band, width: width) else { return nil }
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

    /// The instant, softer version cut from the already-decoded page JPEG.
    /// Cards draw this first and swap in the rendered crop when it arrives.
    nonisolated func quickImage(for page: SubmissionPage, band: CropBand) -> UIImage? {
        guard let stored = PDFProcessingService.shared.loadPageImage(relativePath: page.imageRelativePath)
        else { return nil }
        return Self.cropped(stored, to: band)
    }

    /// Drops the disk copies — the cache is disposable and can grow with a
    /// class's worth of questions.
    func clearDisk() {
        try? FileManager.default.removeItem(at: diskDirectory)
    }

    // MARK: Rendering

    private static func rasterise(page: SubmissionPage, band: CropBand, width: CGFloat) -> UIImage? {
        let source: UIImage?
        if let pdfPath = page.submission?.localPdfRelativePath, !pdfPath.isEmpty {
            let url = FileStorageManager.shared.resolve(pdfPath)
            source = FileManager.default.fileExists(atPath: url.path)
                ? PDFProcessingService.shared.rasterizePage(
                    of: url,
                    index: page.pageIndex,
                    longEdge: renderLongEdge
                )
                : nil
        } else {
            source = nil
        }
        let pageImage = source
            ?? PDFProcessingService.shared.loadPageImage(relativePath: page.imageRelativePath)
        guard let pageImage, let cropped = cropped(pageImage, to: band) else { return nil }

        // Trim to the card's real pixel size: a 2600 px page crop is far more
        // than an 700 pt card at 2x needs, and the extra bytes buy nothing.
        let targetWidth = max(width * UIScreen.main.scale, 320)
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

    private func cacheKey(for page: SubmissionPage, band: CropBand, width: CGFloat) -> String {
        let top = Int((band.top * 1000).rounded())
        let bottom = Int((band.bottom * 1000).rounded())
        let bucket = Int((width / 50).rounded()) * 50
        return "\(page.id.uuidString)_\(top)_\(bottom)_\(bucket)"
    }
}

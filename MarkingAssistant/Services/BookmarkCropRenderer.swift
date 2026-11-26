import Foundation
import UIKit

/// Cuts a bookmark's normalized rect out of a student's stored page image.
///
/// The assignment screen shows one card per bookmark, at the size the grid
/// draws it. Each card is a real crop of the paper — the area the teacher
/// flagged — so the cut is made from a page decoded off the main thread at a
/// higher resolution than the stored 1600 px JPEG, then scaled to the card.
/// Decoding the whole page on the main thread for every card is what would
/// stall the screen the crops are meant to fill.
///
/// The same renderer backs the flattened PDF export: the export calls
/// `image(for:rect:maxPixelSize:)` with a larger target size so a printed crop
/// and the card on screen are cut from the same geometry.
actor BookmarkCropRenderer {
    static let shared = BookmarkCropRenderer()

    /// Resolution the page is decoded at before the crop is cut. Bigger than
    /// any card so the cut keeps its pixels at retina size, smaller than a
    /// full-size bitmap so a class of bookmarks never arrives all at once.
    private static let pageDecodeSize: CGFloat = 2000

    private static let memoryBudget = 96 * 1024 * 1024

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = memoryBudget
        return cache
    }()

    /// One render per key at a time. Two cards showing the same bookmark (the
    /// grid and a re-render during scrolling) share the first decode instead
    /// of racing it.
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    /// Normalized → pixel geometry, shared with the PDF writer.
    struct BookmarkCropGeometry {
        /// Maps a bookmark rect (page fractions, top-left origin) onto an
        /// image of `imageSize` pixels.
        ///
        /// The rect is clamped before it is scaled rather than clipped after:
        /// a bookmark dragged slightly past the paper's edge should still
        /// show the whole flagged area, shifted back inside the page, instead
        /// of a sliver of its edge. The result is integral so the cut never
        /// lands on a half pixel (which blurs), and is intersected with the
        /// image bounds so the outward rounding cannot run off the bitmap.
        static func pixelRect(normalized: CGRect, imageSize: CGSize) -> CGRect {
            guard imageSize.width > 0, imageSize.height > 0 else { return .zero }

            // CGRect.width reports the absolute value, so a negative-size
            // rect looks positive. Read the stored size instead: a rect that
            // was dragged inside out has no area to cut.
            let rawWidth = normalized.size.width
            let rawHeight = normalized.size.height
            guard rawWidth > 0, rawHeight > 0 else { return .zero }
            let width = min(rawWidth, 1)
            let height = min(rawHeight, 1)

            let x = min(max(normalized.minX, 0), 1 - width)
            let y = min(max(normalized.minY, 0), 1 - height)

            let scaled = CGRect(
                x: x * imageSize.width,
                y: y * imageSize.height,
                width: width * imageSize.width,
                height: height * imageSize.height
            )
            return scaled.integral.intersection(CGRect(origin: .zero, size: imageSize))
        }
    }

    // MARK: - Rendering

    /// The instant, softer cut from the canvas's already-decoded page.
    ///
    /// Used only as a placeholder while the crisp crop renders: it reads the
    /// shared page cache synchronously, so it is cheap when the teacher has
    /// just been on that page and must not be the path a cold grid relies on.
    /// Deliberately uncached — the real crop replaces it a moment later.
    nonisolated func quickImage(for page: SubmissionPage, rect: CGRect) -> UIImage? {
        guard
            let pageImage = PDFProcessingService.shared.loadPageImage(
                relativePath: page.imageRelativePath
            ),
            let cgImage = pageImage.cgImage
        else { return nil }

        let pixelRect = BookmarkCropGeometry.pixelRect(
            normalized: rect,
            imageSize: CGSize(width: cgImage.width, height: cgImage.height)
        )
        guard let cut = cgImage.cropping(to: pixelRect) else { return nil }
        return UIImage(cgImage: cut, scale: pageImage.scale, orientation: .up)
    }

    /// The crisp crop, cut from a page decoded off the main thread.
    ///
    /// `maxPixelSize` is the long edge of the returned image in pixels — the
    /// card's drawn size, or the export's rendering density. Results are kept
    /// in a small in-memory cache; a crop costs a few tens of KB.
    func image(
        for page: SubmissionPage,
        rect: CGRect,
        maxPixelSize: CGFloat = 700
    ) async -> UIImage? {
        let key = Self.cacheKey(pageID: page.id, rect: rect, maxPixelSize: maxPixelSize)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let existing = inFlight[key] { return await existing.value }

        let path = page.imageRelativePath
        // Detached: the page decode and the crop are pure image work, and
        // keeping them off this actor means one slow page cannot delay every
        // other card's crop.
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard
                let pageImage = await PDFProcessingService.shared.pageImage(
                    relativePath: path,
                    maxPixelSize: Self.pageDecodeSize
                ),
                let cgImage = pageImage.cgImage
            else { return nil }

            let pixelRect = BookmarkCropGeometry.pixelRect(
                normalized: rect,
                imageSize: CGSize(width: cgImage.width, height: cgImage.height)
            )
            guard pixelRect.width >= 1, pixelRect.height >= 1,
                  let cut = cgImage.cropping(to: pixelRect),
                  let scaled = Self.downsampled(cut, maxPixelSize: maxPixelSize)
            else { return nil }

            return UIImage(cgImage: scaled, scale: 1, orientation: .up)
        }

        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil

        if let image {
            cache.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        }
        return image
    }

    // MARK: - Helpers

    /// Scales the cut so its long edge is at most `maxPixelSize`.
    ///
    /// Drawn with CoreGraphics rather than a UIKit image renderer because this
    /// runs on a background executor, where UIKit's main-thread assumptions
    /// around screen scale and formatters do not belong.
    private static func downsampled(_ image: CGImage, maxPixelSize: CGFloat) -> CGImage? {
        guard maxPixelSize > 0 else { return image }
        let longEdge = CGFloat(max(image.width, image.height))
        guard longEdge > maxPixelSize else { return image }

        let scale = maxPixelSize / longEdge
        let width = max(Int((CGFloat(image.width) * scale).rounded()), 1)
        let height = max(Int((CGFloat(image.height) * scale).rounded()), 1)

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func cost(of image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }

    /// Keyed on the page, the rect to a ten-thousandth of the page (a drag's
    /// sub-pixel noise is not a different crop) and the target size.
    private static func cacheKey(pageID: UUID, rect: CGRect, maxPixelSize: CGFloat) -> String {
        func quantised(_ value: CGFloat) -> Int { Int((value * 10_000).rounded()) }
        return [
            pageID.uuidString,
            "\(quantised(rect.minX))",
            "\(quantised(rect.minY))",
            "\(quantised(rect.width))",
            "\(quantised(rect.height))",
            "\(Int(maxPixelSize.rounded()))",
        ].joined(separator: "_")
    }
}

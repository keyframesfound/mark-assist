import CoreGraphics

/// A downsampled ink map of one page image.
///
/// The AI's note on the paper has to find white space, and the only honest
/// source for "is this spot blank" is the page itself: printed text, ruling
/// and handwriting are all just dark pixels. The map stores one bit per pixel
/// of a shrunk copy of the page, with an integral image on top, so "how much
/// ink is under this rectangle" costs four array reads no matter how large the
/// rectangle is.
///
/// Coordinates are page-normalized (0…1, top-left) at every call site; the
/// pixel grid is an implementation detail, except for `pixelSize`, which the
/// strip search uses to ask row-by-row questions cheaply.
struct PageInkMap {
    /// Width and height of the mask in pixels. Never zero.
    let pixelSize: CGSize
    /// Ink threshold on the 0…255 luminance of the shrunk image. Paper is
    /// bright and ink is not; 178 keeps pencil and light blue ruling while
    /// ignoring the JPEG noise floor.
    static let threshold: UInt8 = 178

    private let width: Int
    private let height: Int
    /// Summed-area table, (width + 1) * (height + 1), row-major.
    private let integral: [Int32]

    /// - Parameters:
    ///   - cgImage: the page, upright, at whatever resolution the caller has.
    ///   - maxWidth: the mask is shrunk to this width at most. 700 px across
    ///     an A4 page is ~0.4 mm per pixel — finer than a pencil stroke.
    init?(cgImage: CGImage, maxWidth: Int = 700) {
        let sourceWidth = cgImage.width
        let sourceHeight = cgImage.height
        guard sourceWidth > 0, sourceHeight > 0, maxWidth > 8 else { return nil }

        let w = min(sourceWidth, maxWidth)
        let h = max(1, Int((Double(sourceHeight) * Double(w) / Double(sourceWidth)).rounded()))
        guard let context = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }

        let bytes = data.bindMemory(to: UInt8.self, capacity: w * h)
        var table = [Int32](repeating: 0, count: (w + 1) * (h + 1))
        let edge = 3
        for y in 0..<h {
            var rowSum: Int32 = 0
            let rowStart = (y + 1) * (w + 1)
            for x in 0..<w {
                let inked = bytes[y * w + x] < Self.threshold && x >= edge && x < w - edge
                if inked { rowSum += 1 }
                table[rowStart + x + 1] = table[rowStart - (w + 1) + x + 1] + rowSum
            }
        }

        self.width = w
        self.height = h
        self.pixelSize = CGSize(width: w, height: h)
        self.integral = table
    }

    /// Ink pixels inside a page-normalized rectangle. A rectangle that runs
    /// off the page is clipped, not rejected — callers clamp candidates to the
    /// sheet anyway, and a partial overlap still has to be measured honestly.
    func ink(in rect: CGRect) -> Int {
        // A null or infinite rect is what an empty intersection hands back;
        // measuring it would trap converting NaN to Int.
        guard !rect.isNull, rect.width.isFinite, rect.height.isFinite else { return 0 }
        let x0 = Int((rect.minX * CGFloat(width)).rounded(.down))
        let y0 = Int((rect.minY * CGFloat(height)).rounded(.down))
        let x1 = Int((rect.maxX * CGFloat(width)).rounded(.up))
        let y1 = Int((rect.maxY * CGFloat(height)).rounded(.up))
        return ink(x0: x0, y0: y0, x1: x1, y1: y1)
    }

    /// Ink pixels inside a pixel rectangle, clipped to the mask.
    func ink(x0: Int, y0: Int, x1: Int, y1: Int) -> Int {
        let l = min(max(x0, 0), width)
        let r = min(max(x1, 0), width)
        let t = min(max(y0, 0), height)
        let b = min(max(y1, 0), height)
        guard r > l, b > t else { return 0 }
        let stride = width + 1
        return Int(
            integral[b * stride + r]
            - integral[t * stride + r]
            - integral[b * stride + l]
            + integral[t * stride + l]
        )
    }

    /// True when any row of the given page-normalized x-range is inked between
    /// two y fractions. Used by the strip search, which walks a narrow column.
    func rowHasInk(x0: CGFloat, x1: CGFloat, y: CGFloat) -> Bool {
        let l = Int((x0 * CGFloat(width)).rounded(.down))
        let r = Int((x1 * CGFloat(width)).rounded(.up))
        let row = Int((y * CGFloat(height)).rounded(.down))
        let next = row + 1
        return ink(x0: l, y0: row, x1: r, y1: next) > 0
    }
}

#if canImport(UIKit)
import UIKit

extension PageInkMap {
    init?(image: UIImage, maxWidth: Int = 700) {
        guard let cgImage = image.cgImage else { return nil }
        self.init(cgImage: cgImage, maxWidth: maxWidth)
    }
}
#endif

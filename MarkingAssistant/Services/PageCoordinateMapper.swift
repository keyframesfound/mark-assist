import CoreGraphics
import Foundation

/// Every coordinate conversion in the app.
///
/// Four systems meet on one page: PDFKit counts points from the bottom-left of
/// a media box that does not always start at zero, Vision normalises from the
/// bottom, Gemini's box_2d grid counts from the top in thousandths, and
/// SwiftUI counts view points from the top-left. Each conversion below is
/// written once, here, and tested against the others — an inline `1 - y`
/// somewhere in a view is how screen and exported PDF drift apart.
enum PageCoordinateMapper {

    // MARK: - Vision → normalized

    /// Vision reports a normalized rect whose origin is the bottom-left of the
    /// image. Top-left page fractions are the same numbers with `y` flipped.
    static func fromVision(_ visionRect: CGRect) -> NormalizedRect {
        NormalizedRect(
            x: visionRect.origin.x,
            y: 1.0 - visionRect.origin.y - visionRect.height,
            width: visionRect.width,
            height: visionRect.height
        ).clamped()
    }

    /// The reverse, for callers that must hand a rect back to Vision.
    static func toVision(_ rect: NormalizedRect) -> CGRect {
        CGRect(
            x: rect.x,
            y: 1.0 - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    // MARK: - PDF ↔ normalized

    /// A PDFKit rect (points, bottom-left origin, relative to `mediaBox`)
    /// in page fractions. The media box is subtracted first: scanned pages
    /// routinely carry a non-zero origin, and skipping it shifts every box.
    static func fromPDF(_ pdfRect: CGRect, mediaBox: CGRect) -> NormalizedRect {
        let width = max(mediaBox.width, 1)
        let height = max(mediaBox.height, 1)
        let nx = (pdfRect.origin.x - mediaBox.origin.x) / width
        let ny = 1.0 - ((pdfRect.origin.y - mediaBox.origin.y + pdfRect.height) / height)
        return NormalizedRect(
            x: nx,
            y: ny,
            width: pdfRect.width / width,
            height: pdfRect.height / height
        ).clamped()
    }

    static func toPDF(_ rect: NormalizedRect, mediaBox: CGRect) -> CGRect {
        let width = rect.width * mediaBox.width
        let height = rect.height * mediaBox.height
        let x = mediaBox.origin.x + rect.x * mediaBox.width
        let y = mediaBox.origin.y + (1.0 - rect.y - rect.height) * mediaBox.height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - normalized ↔ view

    /// The rect as the page is currently drawn.
    static func toView(_ rect: NormalizedRect, pageBounds: CGRect) -> CGRect {
        CGRect(
            x: pageBounds.origin.x + rect.x * pageBounds.width,
            y: pageBounds.origin.y + rect.y * pageBounds.height,
            width: rect.width * pageBounds.width,
            height: rect.height * pageBounds.height
        )
    }

    static func fromView(_ viewRect: CGRect, pageBounds: CGRect) -> NormalizedRect {
        let width = max(pageBounds.width, 1)
        let height = max(pageBounds.height, 1)
        return NormalizedRect(
            x: (viewRect.origin.x - pageBounds.origin.x) / width,
            y: (viewRect.origin.y - pageBounds.origin.y) / height,
            width: viewRect.width / width,
            height: viewRect.height / height
        ).clamped()
    }

    // MARK: - Gemini box_2d

    /// Gemini's `[ymin, xmin, ymax, xmax]` in thousandths, if a loose-paper
    /// fallback ever asks for boxes instead of block IDs.
    static func fromGeminiBox2D(_ box: [Int]) -> NormalizedRect? {
        guard box.count == 4 else { return nil }
        let ymin = CGFloat(box[0]) / 1000.0
        let xmin = CGFloat(box[1]) / 1000.0
        let ymax = CGFloat(box[2]) / 1000.0
        let xmax = CGFloat(box[3]) / 1000.0
        guard xmax >= xmin, ymax >= ymin else { return nil }
        return NormalizedRect(x: xmin, y: ymin, width: xmax - xmin, height: ymax - ymin)
            .clamped()
    }
}

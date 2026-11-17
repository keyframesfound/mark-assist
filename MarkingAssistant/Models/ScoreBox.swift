import CoreGraphics
import Foundation

/// The red box in a question's right margin.
///
/// A hand-written score used to count anywhere near a question, which meant
/// the teacher had to remember where "near" ended and the recogniser had to
/// guess which question a stray digit belonged to. Now every question has one
/// marked place to write the score: ink inside this box settles the mark, ink
/// outside it is ordinary annotation on the page.
struct ScoreBox: Equatable {
    /// The question this box settles.
    var questionRef: String
    /// Page-normalized rect (0…1, top-left origin) — the same space as
    /// `QuestionResult.anchorX/Y`, so paper, crops and export agree.
    var rect: CGRect

    /// Box proportions as page fractions. A4 on an iPad draws the page a few
    /// hundred points wide, so 0.105 of the width is a comfortably large
    /// target for a single digit, and 0.058 of the height clears the spacing
    /// between neighbouring questions on a typical worksheet.
    static let width: CGFloat = 0.105
    static let height: CGFloat = 0.058
    /// Distance kept from the page's right edge.
    static let trailingInset: CGFloat = 0.014

    /// Where a question's box sits: hard against the right margin, level with
    /// the mark's anchor (the right edge of the answer).
    ///
    /// Inside the question feed the crop is only one band of the page, so the
    /// box is clamped into that band — a box outside the card is a box nobody
    /// can write in.
    static func placement(
        for questionRef: String,
        anchorY: Double,
        band: CropBand? = nil
    ) -> ScoreBox {
        let x = 1 - trailingInset - width
        var y = min(max(CGFloat(anchorY) - height / 2, 0.006), 0.994 - height)
        if let band {
            let top = CGFloat(band.top) + 0.004
            let bottom = CGFloat(band.bottom) - height - 0.004
            y = bottom >= top ? min(max(y, top), bottom) : max(top, 0)
        }
        return ScoreBox(
            questionRef: questionRef,
            rect: CGRect(x: x, y: y, width: width, height: height)
        )
    }

    /// True when ink centred on `point` was written in this box.
    ///
    /// The tolerance is a hair wider than the drawn box: a digit hurried onto
    /// the border still counts, while a number written across the page — the
    /// old behaviour — does not.
    func contains(_ point: CGPoint) -> Bool {
        let tolerated = rect.insetBy(
            dx: -ScoreBox.width * 0.16,
            dy: -ScoreBox.height * 0.22
        )
        return tolerated.contains(point)
    }

    /// The box's on-screen frame for a page drawn at this size.
    func frame(pageWidth: CGFloat, pageHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX * pageWidth,
            y: rect.minY * pageHeight,
            width: rect.width * pageWidth,
            height: rect.height * pageHeight
        )
    }

    /// Room the box reserves on the page's trailing edge, in points — the AI
    /// badge shifts left of it rather than floating over the writing space.
    func reservedTrailingWidth(pageWidth: CGFloat) -> CGFloat {
        pageWidth - rect.minX * pageWidth + 4
    }
}

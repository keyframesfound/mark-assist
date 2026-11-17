import Foundation

/// A vertical slice of a page — the band a question's answer occupies.
///
/// Normalized 0…1 with a top-left origin, the same coordinate space as
/// `QuestionResult.anchorY` and `OCRTextBlock.y`, so a band can be compared
/// against marks and OCR lines without any conversion.
struct CropBand: Equatable, Hashable {
    /// Top edge, 0…1.
    var top: Double
    /// Bottom edge, 0…1.
    var bottom: Double
    /// True when an OCR line for the question's own ref label sits inside the
    /// band — i.e. the crop was framed from the paper's printed numbering
    /// rather than from the answer alone.
    var sawLabel: Bool = false

    var height: Double { max(bottom - top, 0.001) }

    func contains(_ y: Double) -> Bool { y >= top - 0.0001 && y <= bottom + 0.0001 }

    /// A band guaranteed to hold the answer, used before OCR has been read or
    /// when a page has no text at all.
    ///
    /// `meaning` matters because two different numbers pass for an anchor: a
    /// mark's anchor sits at the *end* of the answer, so its crop runs
    /// backwards; a rubric anchor sits on the question's printed *line*, so
    /// its crop runs forwards. Guessing one direction for both is what put
    /// the next question — or the page heading — inside the frame. The printed
    /// question number is not guaranteed to be in frame here; cards carrying an
    /// unlabelled band say so rather than pretending.
    enum AnchorMeaning {
        /// A mark's anchor: the last line of the student's answer.
        case answerEnd
        /// A rubric anchor: the question's own printed line.
        case questionLine
    }

    static func fallback(around anchorY: Double, meaning: AnchorMeaning = .questionLine) -> CropBand {
        let anchor = min(max(anchorY, 0.03), 0.97)
        switch meaning {
        case .questionLine:
            let top = max(anchor - 0.02, 0.01)
            return CropBand(top: top, bottom: min(top + 0.11, 0.99), sawLabel: false)
        case .answerEnd:
            let bottom = min(anchor + 0.02, 0.99)
            let top = max(bottom - 0.12, 0.01)
            return CropBand(top: top, bottom: max(bottom, top + 0.01), sawLabel: false)
        }
    }
}

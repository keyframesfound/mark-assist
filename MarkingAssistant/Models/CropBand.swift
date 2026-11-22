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
            // Same readable minimum as a framed band, with the question line
            // in the middle rather than at the top edge.
            let top = max(anchor - 0.06, 0.01)
            return CropBand(top: top, bottom: min(top + 0.19, 0.99), sawLabel: false)
        case .answerEnd:
            let bottom = min(anchor + 0.02, 0.99)
            let top = max(bottom - 0.19, 0.01)
            return CropBand(top: top, bottom: max(bottom, top + 0.01), sawLabel: false)
        }
    }
}

extension CropBand {
    /// Grows the band until `boxCount` full-size score boxes fit in the
    /// margin without touching. The teacher's crop decides *what* the card is
    /// about; this only makes the card tall enough to show every mark box,
    /// extending downwards first and back towards the top when the crop sits
    /// at the bottom of the page.
    func expandedToFit(boxCount: Int, tickRows: Bool = false) -> CropBand {
        var needed = Double(ScoreBox.requiredBandHeight(for: boxCount))
        if tickRows {
            // Each box may carry a tick bar under it. The bar is a fixed
            // number of points, so the band grows by an approximation of its
            // height in page fractions; `placements` still fits the column to
            // whatever it is actually given.
            needed += Double(boxCount) * Double(ScoreBox.tickRowFraction)
        }
        guard needed > height + 0.0001 else { return self }

        var top = self.top
        var bottom = self.bottom
        var remaining = needed - height

        let down = min(1 - bottom, remaining)
        bottom += down
        remaining -= down

        if remaining > 0.0001 {
            let up = min(top, remaining)
            top -= up
            remaining -= up
        }
        if remaining > 0.0001 {
            // The page itself is shorter than the stack: show all of it and
            // let `placements` thin the boxes rather than overlap them.
            top = 0
            bottom = 1
        }
        return CropBand(top: top, bottom: bottom, sawLabel: sawLabel)
    }

    /// Maps a rectangle drawn on a crop — in the card's points — into this
    /// band's slice of the page, normalized 0–1.
    ///
    /// A crop shows exactly the band, so a highlight drawn anywhere in the
    /// feed lands on the same part of the student's page it was drawn over.
    func pageRect(forCropRect rect: CGRect, cropSize: CGSize) -> CGRect {
        let cropWidth = max(cropSize.width, 1)
        let cropHeight = max(cropSize.height, 1)
        let x = min(max(rect.minX / cropWidth, 0), 1)
        let y = min(max(rect.minY / cropHeight, 0), 1)
        let w = min(max(rect.width / cropWidth, 0), 1 - x)
        let h = min(max(rect.height / cropHeight, 0), 1 - y)
        return CGRect(
            x: x,
            y: CGFloat(top) + y * CGFloat(height),
            width: w,
            height: h * CGFloat(height)
        )
    }

    /// True when any part of a normalized page rect falls inside the band —
    /// the highlights a crop can show.
    func intersects(originY: Double, rectHeight: Double) -> Bool {
        originY + rectHeight > top && originY < bottom
    }
}

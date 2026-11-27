import Foundation

/// Frames the crop a question's answers are shown in.
///
/// The band is driven by the paper, not by a template: it starts at the OCR
/// line carrying the question's own ref label — so the number is always in
/// the picture — and stops just short of the next question on the page.
/// Anchors bound it from above and below, which keeps it sane on a page the
/// recogniser found no text on.
enum CropBandCalculator {
    /// Smallest crop worth showing. One question plus its answer is often a
    /// single printed line; at the old 0.095 a card could not hold the
    /// question and its mark without crowding the words. The band is doubled
    /// and centred on the question, so a short answer sits in the middle of a
    /// card with room above and below.
    static let minHeight = 0.19
    /// Largest crop: past this a "question" is really a whole page.
    static let maxHeight = 0.46
    /// Padding above the printed question line.
    static let labelPadding = 0.016
    /// Gap kept above the next question's answer.
    static let nextQuestionGap = 0.022
    /// Clearance kept below this question's answer, so the mark drawn beside
    /// it is never sliced by the card's edge. A mark is roughly a third of a
    /// line taller than the text it trails.
    static let answerClearance = 0.022
    /// How far above the answer a band may start when there is no label.
    static let lead = 0.085
    /// A band never crosses further than this above the answer, even when the
    /// label line sits unusually high.
    static let maxLead = 0.30

    /// A band drawn from the vision model's boxes: from the printed question
    /// number down to the end of the student's answer. The next printed
    /// question on the same page caps it, so a generous box can never swallow
    /// the following answer.
    static func band(
        for region: QuestionRegion,
        nextQuestionTop: Double?
    ) -> CropBand {
        let top = max(
            min(region.questionBox.minY, region.answerBox.minY) - labelPadding,
            0.005
        )
        let answerBottom = max(region.answerBox.maxY, region.questionBox.maxY)
        let hardStop = (nextQuestionTop ?? 1) - 0.004
        let bottom = max(
            min(answerBottom + answerClearance, hardStop),
            top + 0.01
        )
        let centred = centre(top, bottom)
        return CropBand(top: centred.top, bottom: centred.bottom, sawLabel: true)
    }

    /// Grows a content band to the readable minimum by moving its top up and
    /// its bottom down by the same amount, so the question stays in the middle
    /// of the card instead of hugging its top edge. Only the page bounds and
    /// the ceiling ever stop it.
    private static func centre(_ contentTop: Double, _ contentBottom: Double) -> (top: Double, bottom: Double) {
        var top = contentTop
        var bottom = contentBottom
        if bottom - top < minHeight {
            let extra = minHeight - (bottom - top)
            top -= extra / 2
            bottom += extra / 2
            if top < 0.004 {
                bottom += 0.004 - top
                top = 0.004
            }
            if bottom > 0.996 {
                top -= bottom - 0.996
                bottom = 0.996
            }
            top = max(top, 0.004)
            bottom = min(bottom, 0.996)
        }
        if bottom - top > maxHeight {
            let middle = (top + bottom) / 2
            top = max(middle - maxHeight / 2, 0.004)
            bottom = min(top + maxHeight, 0.996)
            top = max(bottom - maxHeight, 0.004)
        }
        return (top, bottom)
    }

    /// The next question printed below `ref` on the same page, if any.
    static func nextQuestionTop(
        for ref: String,
        in regions: [QuestionRegion]
    ) -> Double? {
        guard let own = regions.first(where: { $0.questionRef == ref }) else { return nil }
        let columns = PageColumns(boxes: regions.map(\.questionBox))
        return regions
            .filter {
                $0.questionRef != ref
                    && columns.sharesColumn($0.questionBox, own.questionBox)
                    && $0.questionBox.minY > own.questionBox.minY + 0.001
            }
            .map(\.questionBox.minY)
            .min()
    }

    /// - Parameters:
    ///   - ref: the question's ref, e.g. `"1(b)"`.
    ///   - anchorY: where this student's answer to the question ends.
    ///   - otherAnchorsOnPage: anchors of the *other* questions sharing the
    ///     page — they bound the band so two crops never overlap.
    ///   - blocks: OCR lines for the page, normalized top-left.
    static func band(
        for ref: String,
        anchorY: Double,
        otherAnchorsOnPage: [Double],
        blocks: [OCRTextBlock]
    ) -> CropBand {
        let anchor = min(max(anchorY, 0.02), 0.98)
        let variants = refVariants(for: ref)
        // The closest printed label at or above the answer. A worksheet puts
        // its ref on its own line; a script may put it in the margin.
        let label = blocks
            .filter { $0.y <= anchor + 0.005 && matches($0.text, variants: variants) }
            .max { $0.y < $1.y }

        var top = label.map { $0.y - labelPadding } ?? (anchor - lead)
        // Never cross the previous question's answer.
        if let previous = otherAnchorsOnPage.filter({ $0 < anchor }).max() {
            top = max(top, previous + 0.012)
        }
        // Never crop below the answer's own start: something must be visible.
        top = min(top, anchor - 0.02)
        // And never wander so far up that the band becomes the page above.
        top = max(top, anchor - maxLead)
        top = max(top, 0.01)

        var bottom: Double
        if let next = otherAnchorsOnPage.filter({ $0 > anchor }).min() {
            bottom = next - nextQuestionGap
        } else {
            bottom = anchor + 0.26
        }
        // The next question's *printed line* is a tighter edge than its
        // answer's anchor: it stops the crop before the following question's
        // text leaks into this one. It only has to clear that line's glyphs,
        // though — a fixed gap is too generous on a page whose answers are
        // written close to the next number, and it was cutting the answer and
        // its mark instead of protecting them.
        var nextNumberEdge: Double?
        if let nextLabel = blocks
            .filter({ $0.y > anchor && looksLikePrintedRef($0.text) })
            .min(by: { $0.y < $1.y }) {
            let clearance = max(0.005, nextLabel.height * 0.2)
            nextNumberEdge = nextLabel.y - clearance
            bottom = min(bottom, nextNumberEdge ?? bottom)
        }
        // Whatever the bounds, this question's answer line and the mark drawn
        // beside it must fit inside the crop.
        let answerEdge = anchor + answerClearance
        bottom = max(bottom, min(answerEdge, nextNumberEdge ?? answerEdge))
        // A readable minimum, centred on the question. Showing the next
        // question's first line is the accepted trade: a card too short to
        // read is worse than one with context below it.
        let centred = centre(top, bottom)
        top = centred.top
        bottom = min(centred.bottom, 0.99)

        let sawLabel = label.map { block in
            block.y >= top - 0.0001 && block.y + block.height <= bottom + 0.0001
        } ?? false
        return CropBand(top: top, bottom: bottom, sawLabel: sawLabel)
    }

    // MARK: Ref matching

    /// Mirrors `AnchorPlacementService`, so a label the placement logic
    /// recognises is a label the cropper recognises.
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
    }

    static func refVariants(for ref: String) -> [String] {
        let base = normalized(ref)
        let stripped = base
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        return stripped == base ? [base] : [base, stripped]
    }

    /// Prefix match: `"1"` matches `"1 A 4.0 kg…"` but not `"10 N…"`; a ref
    /// ending in `)` always matches its printed line.
    static func matches(_ text: String, variants: [String]) -> Bool {
        let normalized = normalized(text)
        return variants.contains { ref in
            guard normalized.hasPrefix(ref) else { return false }
            if ref.hasSuffix(")") { return true }
            let rest = normalized.dropFirst(ref.count)
            return !(rest.first?.isNumber ?? false)
        }
    }

    /// Printed question refs, including ones the rubric never extracted:
    /// `"3(b)"`, `"4."`, `"2:"`, or a bare `"5"` on its own line. Mirrors
    /// `AnchorPlacementService`, so both agree on where a question begins.
    private static let genericRefPattern = try? NSRegularExpression(
        pattern: "^(\\d{1,2}(\\([a-z]{1,2}\\))+|\\d{1,2}[a-z]?[.:]?)$"
    )

    static func looksLikePrintedRef(_ text: String) -> Bool {
        guard let genericRefPattern else { return false }
        let normalized = normalized(text)
        guard normalized.count <= 10 else { return false }
        let range = NSRange(normalized.startIndex..., in: normalized)
        return genericRefPattern.firstMatch(in: normalized, range: range) != nil
    }
}

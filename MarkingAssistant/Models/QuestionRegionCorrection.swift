import Foundation

/// Puts each detected question box back on its printed label.
///
/// The model is good at *seeing* a question and its answer, and unreliable
/// about where on the page the question's own line sits. On the papers this app
/// receives — one column, one PDF page per page of the paper — the printed
/// number is the ground truth: Vision reads machine-printed text well, and the
/// line that starts with the ref is the line the question begins on. When the
/// two disagree by more than a line, the label wins.
///
/// Deterministic, on-device, and free: it only reuses OCR lines the page
/// already has.
enum QuestionRegionCorrection {
    /// How far a box may sit from its label before the label is preferred.
    /// A line or so: below this the model is within its own accuracy and
    /// moving the box would only add noise.
    static let tolerance: Double = 0.04

    /// Clear paper kept between a printed label and the answer beneath it.
    static let answerGap: Double = 0.004

    static func apply(_ regions: [QuestionRegion], ocrBlocks: [OCRTextBlock]) -> [QuestionRegion] {
        guard !regions.isEmpty, !ocrBlocks.isEmpty else { return regions }
        return regions.map { region in
            guard let label = printedLabel(for: region.questionRef, in: ocrBlocks),
                  abs(region.questionBox.minY - label.y) > tolerance
            else { return region }

            var box = region.questionBox
            let top = min(max(label.y, 0), 0.98)
            box.y = top
            box.h = min(max(box.h, 0.008), 1 - top)

            var answer = region.answerBox
            // An answer sits below its question. Lift a box the model placed
            // above the printed number; never push one further down — that
            // would cover the working it was framing correctly.
            if answer.minY < box.maxY + answerGap {
                answer.y = min(box.maxY + answerGap, 0.98)
                answer.h = min(max(answer.h, 0.008), 1 - answer.y)
            }

            return QuestionRegion(
                questionRef: region.questionRef,
                questionBox: box.clamped(),
                answerBox: answer.clamped()
            )
        }
    }

    /// The page's line that starts with this question's ref, topmost first.
    ///
    /// A single-column paper prints each question once, so the first line
    /// carrying the ref is its label. Refs are matched with the same rules the
    /// placer and the cropper use, so all three agree on what a label is.
    static func printedLabel(for ref: String, in blocks: [OCRTextBlock]) -> OCRTextBlock? {
        let variants = CropBandCalculator.refVariants(for: ref)
        return blocks
            .filter { CropBandCalculator.matches($0.text, variants: variants) }
            .min { $0.y < $1.y }
    }
}

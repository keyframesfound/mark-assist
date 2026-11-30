import Foundation

/// Fits a detected answer box to the writing the page actually holds.
///
/// The vision pass is good at *where* an answer is and poor at its edges: on a
/// wide paper it returns the whole option line for a ticked letter, and the
/// answer box for a written answer runs to the printed margin instead of to
/// the last stroke. The page already knows where the ink is — on-device OCR
/// reads handwriting as text — so the box follows the recognised lines instead
/// of the model's guess.
///
/// Deterministic and free: no second vision pass, no network.
enum AnswerRegionRefiner {
    /// Clear space kept between an answer and the next printed question.
    static let gap = 0.006
    /// Half a line of breathing room past the last recognised stroke.
    private static let inkPadding = 0.004
    /// A trim never cuts an answer box below one line of handwriting.
    private static let minimumAnswerHeight = 0.012
    /// The widest gap that still counts as the next line of the same answer.
    /// Handwriting sits a line apart; printed text further down starts after a
    /// wider gap than this.
    private static let lineGap = 0.018
    /// A line this much further left than anything written so far, and this
    /// wide, is the printed page rather than the student: it is the next
    /// question or a heading, and the answer ended above it. A long answer
    /// whose own lines all start at the page margin never trips this — its
    /// lines share a left edge.
    private static let printedLineWidth = 0.35
    /// A box wider than this after fitting swallowed the page, not an answer.
    static let widestPlausible: Double = 0.82
    /// Nor can an answer be this tall and still be one answer.
    static let tallestPlausible: Double = 0.30

    static func refine(
        _ regions: [QuestionRegion],
        ocrBlocks: [OCRTextBlock] = []
    ) -> [QuestionRegion] {
        guard !regions.isEmpty else { return regions }

        // Reading order is what gives each answer its floor: the next printed
        // question on the page. Ties happen in a multiple-choice grid, where
        // row-mates share a y; sorting by x keeps the result stable.
        let ordered = regions.sorted {
            $0.questionBox.minY == $1.questionBox.minY
                ? $0.questionBox.minX < $1.questionBox.minX
                : $0.questionBox.minY < $1.questionBox.minY
        }

        var refined: [QuestionRegion] = []
        refined.reserveCapacity(ordered.count)
        for (index, region) in ordered.enumerated() {
            var answer = region.answerBox
            let nextQuestionTop = index + 1 < ordered.count
                ? ordered[index + 1].questionBox.minY
                : 1.0
            let floor = nextQuestionTop - gap

            // Detection that reached into the next question's printed line is
            // wrong about the end; the floor is right.
            if nextQuestionTop < 0.999, floor >= answer.minY, answer.maxY > floor {
                let trimmed = max(floor, answer.minY + minimumAnswerHeight)
                answer.h = max(trimmed - answer.y, 0.001)
            }

            if let run = inkRun(below: answer, floor: floor, blocks: ocrBlocks) {
                // The writing wins on both axes. The box's own top and left
                // are kept where ink already fills them — the model is good
                // at where an answer starts — and only the edges the page
                // disagrees with are replaced.
                let left = max(run.minX - inkPadding, answer.minX - 0.02)
                let right = min(run.maxX + inkPadding, answer.maxX + 0.03)
                if right - left > 0.04 {
                    answer.x = left
                    answer.w = right - left
                }
                let bottom = max(min(run.maxY + inkPadding, floor), answer.minY + minimumAnswerHeight)
                // Grow to the last stroke, or cut back to it when detection
                // ran on into the printed page.
                if abs(bottom - answer.maxY) > 0.001 {
                    answer.h = bottom - answer.minY
                }
            }

            refined.append(
                QuestionRegion(
                    questionRef: region.questionRef,
                    questionBox: region.questionBox,
                    answerBox: answer.clamped()
                )
            )
        }
        return refined
    }

    /// The ink that belongs to this answer: the run of recognised lines that
    /// starts inside the box and continues at handwriting spacing.
    ///
    /// OCR also reads the printed page, so a run stops when the next line is
    /// further away than a line of writing, or when it is a full-width line
    /// starting at the page's own text margin — that is the next printed
    /// question, and the answer is over.
    private static func inkRun(
        below answer: NormalizedBox,
        floor: Double,
        blocks: [OCRTextBlock]
    ) -> (minX: Double, maxX: Double, maxY: Double)? {
        let lines = blocks
            .filter { block in
                guard block.height > 0, block.y < floor else { return false }
                guard block.y >= answer.minY - 0.010 else { return false }
                let overlap = min(block.x + block.width, answer.maxX)
                    - max(block.x, answer.minX)
                return overlap > 0.02
            }
            .sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }

        // The run has to *begin* at this answer. A first recognised line
        // already a gap below the box means OCR did not see the student's ink,
        // and whatever it read further down belongs to the page.
        guard let first = lines.first, first.y <= answer.maxY + lineGap else { return nil }
        var minX = first.x
        var maxX = first.x + first.width
        var runBottom = min(first.y + first.height, max(floor, first.y))
        var previousHeight = first.height

        for line in lines.dropFirst() {
            let reach = max(lineGap, previousHeight * 0.75)
            guard line.y <= runBottom + reach else { break }
            guard line.y < floor else { break }
            // A wide line that starts left of everything written so far is
            // the printed page, not the student's next line.
            if line.x < minX - 0.01, line.width > printedLineWidth { break }
            minX = min(minX, line.x)
            maxX = max(maxX, line.x + line.width)
            runBottom = max(runBottom, min(line.y + line.height, max(floor, line.y)))
            previousHeight = line.height
        }
        return (minX, maxX, runBottom)
    }
}

import Foundation

/// Grows a detected answer box down to the work the page actually holds, and
/// trims it when detection has run into the next question.
///
/// The vision pass is reliable about where an answer starts and unreliable
/// about where it stops. On the Unit E paper it left the last handwriting line
/// outside the box for 16(d), and on 17(d) it swallowed the printed start of
/// the next question. The page already knows both edges — the next question's
/// number, and the OCR lines of the answer itself — so the boxes follow them
/// instead of the model's guess.
///
/// Deterministic and free: no second vision pass, no network.
enum AnswerRegionRefiner {
    /// Clear space kept between an answer and the next printed question.
    static let gap = 0.006
    /// A trim never cuts an answer box below one line of handwriting.
    private static let minimumAnswerHeight = 0.012
    /// Half a line of breathing room past the last recognised stroke.
    private static let inkPadding = 0.004
    /// The gap between two lines of the same answer. Handwriting sits a
    /// couple of points apart; a printed heading, a section title or the page
    /// footer starts after a wider one.
    private static let lineGap = 0.012
    /// More empty paper than this under the last recognised line means the box
    /// is not framing the answer: it was written by an earlier build, or the
    /// model guessed a whole section. Trimming it back is safe above three
    /// lines; below that the box is left alone.
    private static let overshoot = 0.08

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
            // A row of multiple-choice ticks starts level with its question,
            // so its floor sits above the answer itself: those are not
            // answers running long, they are a grid, and they stay put.
            if nextQuestionTop < 0.999, floor >= answer.minY, answer.maxY > floor {
                let trimmed = max(floor, answer.minY + minimumAnswerHeight)
                answer.h = max(trimmed - answer.y, 0.001)
            }

            if let run = inkRunBottom(below: answer, floor: floor, blocks: ocrBlocks) {
                // The writing wins. A student who writes into the margin beside
                // the next question still wrote the answer there, and a box that
                // stops at that question's top leaves the last line outside —
                // which is exactly the complaint this fixes.
                let target = run > floor ? run + inkPadding : min(run + inkPadding, floor)
                if target > answer.maxY {
                    answer.h = target - answer.y
                } else if answer.maxY - target > overshoot {
                    answer.h = max(target - answer.y, minimumAnswerHeight)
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

    /// The lowest line in the run of writing that starts at this answer.
    ///
    /// OCR sees handwriting as text, so its line boxes are the only free
    /// measure of where the student stopped writing. But OCR also reads the
    /// printed page: the section heading and the next question below a
    /// multiple-choice tick, or the footer under the last answer, are not part
    /// of the answer. Following only the *contiguous* run — each line starting
    /// where the previous one ended, within a line's gap — keeps the box on the
    /// student's work and off everything printed below it.
    private static func inkRunBottom(
        below answer: NormalizedBox,
        floor: Double,
        blocks: [OCRTextBlock]
    ) -> Double? {
        let start = answer.minY - inkPadding
        let lines = blocks
            .filter { $0.y >= start && $0.y <= floor && $0.height > 0 }
            .sorted { $0.y < $1.y }

        // The run has to begin at this answer. If the first recognised line is
        // already a gap below the box, OCR did not see the student's ink and
        // anything further down belongs to the page, not the answer.
        guard let first = lines.first, first.y <= answer.maxY + lineGap else {
            return nil
        }
        var runBottom = min(first.y + first.height, floor)
        for line in lines.dropFirst() {
            // A break here means white space wider than a line gap: the run
            // has ended, whatever OCR read further down.
            guard line.y <= runBottom + lineGap else { break }
            runBottom = max(runBottom, min(line.y + line.height, floor))
        }
        return runBottom
    }
}

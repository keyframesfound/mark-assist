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

            // A one-line answer — a ticked option, "True", a single value —
            // should sit on the marks it is about. Detection places these a
            // little high and left often enough to be visible on the grid, so
            // the box is re-fitted to the OCR block at its centre: OCR reads
            // the handwritten letter as text, and that text sits exactly where
            // the writing does.
            if answer.h <= singleLineHeight,
               let snapped = snapToSingleLine(answer, blocks: ocrBlocks) {
                answer = snapped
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

    /// At or below this the answer is one line — an option, a word, a number.
    private static let singleLineHeight = 0.062
    /// Breathing room around the recognised glyphs.
    private static let glyphPadding = 0.009

    /// Re-fits a one-line box onto the recognised text at its centre.
    ///
    /// Only blocks that look like a word or a letter are candidates, and the
    /// result has to stay small: this is a nudge onto the writing, not a licence
    /// for the box to swallow the cell around it.
    private static func snapToSingleLine(
        _ box: NormalizedBox,
        blocks: [OCRTextBlock]
    ) -> NormalizedBox? {
        guard !blocks.isEmpty else { return nil }
        let rect = box.cgRect
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        // The smallest recognised block that actually contains the box's centre
        // — that is the ticked letter, not the heading above it or a whole
        // row of options.
        let candidates = blocks.compactMap { block -> (CGRect, CGFloat)? in
            guard block.height > 0, block.width > 0,
                  block.height <= singleLineHeight,
                  block.width <= 0.12
            else { return nil }
            let blockRect = CGRect(x: block.x, y: block.y, width: block.width, height: block.height)
            guard blockRect.contains(centre) else { return nil }
            return (blockRect, blockRect.width * blockRect.height)
        }
        guard let best = candidates.min(by: { $0.1 < $1.1 }) else { return nil }
        let fitted = best.0.insetBy(dx: -glyphPadding, dy: -glyphPadding)
        // A nudge onto the writing, never a redraw: the fitted box may grow a
        // hair past the detected one, not past the cell it sits in.
        guard fitted.width <= box.w + 0.03,
              fitted.height <= box.h + 0.02,
              fitted.height <= singleLineHeight + 0.02
        else { return nil }
        return NormalizedBox(
            x: fitted.minX,
            y: fitted.minY,
            w: fitted.width,
            h: fitted.height
        )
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

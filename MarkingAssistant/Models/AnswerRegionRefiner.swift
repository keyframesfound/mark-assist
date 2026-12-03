import Foundation

/// Fits a detected answer box to the writing the page actually holds.
///
/// The vision pass is good at *where* an answer is and poor at its edges: on a
/// wide paper it returns the whole option line for a ticked letter, and the
/// answer box for a written answer stops at a line the model guessed rather
/// than at the last stroke. The page already knows where the ink is — on-device
/// OCR reads handwriting as text — so the box follows the recognised lines
/// instead of the model's guess.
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
    /// wider gap.
    private static let lineGap = 0.018
    /// A line this much further left than anything written so far, and this
    /// wide, is the printed page rather than the student: it is the next
    /// question or a heading, and the answer ended above it. A long answer
    /// whose own lines all start at the page margin never trips this — its
    /// lines share a left edge.
    private static let printedLineWidth = 0.35
    /// Blank paper this shallow below the last recognised line still counts
    /// as "the answer filled its space", and the box runs on to the next
    /// printed question. OCR misses a line now and then; cutting at the last
    /// line it saw trimmed real writing short. A wider gap is a genuine end.
    private static let endTolerance: Double = 0.06
    /// Clear paper kept above the next question's printed line. The line's
    /// own OCR box starts a little above its glyphs, so this is the gap that
    /// puts the border just clear of them rather than through their tops.
    private static let printClearance: Double = 0.003
    /// Answers narrower than this are cells, not writing: a ticked box, a
    /// letter in a printed square, a word in a blank. The page's grid already
    /// frames them, and fitting them to a recognised line — which OCR reads
    /// merged with the question number next to it — made a neat row of cells
    /// into cells of three different heights.
    static let tagWidth: Double = 0.10
    /// A box wider than this after fitting swallowed the page, not an answer.
    static let widestPlausible: Double = 0.82
    /// Nor can an answer be this tall and still be one answer.
    static let tallestPlausible: Double = 0.30

    static func isUsable(_ region: QuestionRegion) -> Bool {
        region.isPlausible && region.answerBox.w <= widestPlausible
            && region.answerBox.h <= tallestPlausible
    }

    static func resolve(
        detected: [String: QuestionRegion],
        fallbacks: [String: QuestionRegion],
        ocrBlocks: [OCRTextBlock]
    ) -> [String: QuestionRegion] {
        var regions = detected.filter { isUsable($0.value) }
        regions.merge(fallbacks) { detected, _ in detected }
        return Dictionary(
            refine(Array(regions.values), ocrBlocks: ocrBlocks).map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    static func refine(
        _ regions: [QuestionRegion],
        ocrBlocks: [OCRTextBlock] = []
    ) -> [QuestionRegion] {
        guard !regions.isEmpty else { return regions }

        // Reading order is what gives each answer its floor: the next printed
        // question on the page. Ties happen in a multiple-choice grid, where
        // row-mates share a y; sorting by x keeps the result stable.
        let ordered = regions.sorted {
            if $0.questionBox.minY != $1.questionBox.minY {
                return $0.questionBox.minY < $1.questionBox.minY
            }
            if $0.questionBox.minX != $1.questionBox.minX {
                return $0.questionBox.minX < $1.questionBox.minX
            }
            return $0.questionRef < $1.questionRef
        }
        let placed = fitTagRows(ordered, blocks: ocrBlocks)

        var refined: [QuestionRegion] = []
        refined.reserveCapacity(ordered.count)
        for region in placed {
            var answer = region.answerBox
            guard answer.w >= tagWidth else {
                refined.append(
                    QuestionRegion(
                        questionRef: region.questionRef,
                        questionBox: region.questionBox,
                        answerBox: answer.clamped()
                    )
                )
                continue
            }
            // The next question *below* this answer. A row-mate shares the
            // answer's own line and must not act as the floor: in a grid it
            // would sit above the answer and empty the band.
            let left = min(region.questionBox.minX, answer.minX)
            let right = max(region.questionBox.maxX, answer.maxX)
            let nextTop = ordered.first { next in
                guard next.questionRef != region.questionRef,
                      next.questionBox.minY > max(answer.minY, region.questionBox.minY) + 0.004
                else { return false }
                // Compare the question and answer spans so an indented answer
                // still stops at the next question in its own column.
                return min(right, next.questionBox.maxX) - max(left, next.questionBox.minX) > 0.006
            }?.questionBox.minY
            let floor = nextTop.map { $0 - gap } ?? 0.994

            if let run = inkRun(below: answer, floor: floor, blocks: ocrBlocks) {
                // The writing wins on both axes. The box's own top is kept —
                // the model is good at where an answer starts — and only the
                // edges the page disagrees with are replaced.
                let left = max(run.minX - inkPadding, answer.minX - 0.02)
                let right = min(run.maxX + inkPadding, answer.maxX + 0.03)
                if right - left > 0.04 {
                    answer.x = left
                    answer.w = right - left
                }
                let strokeEnd = run.maxY + inkPadding
                // Where the answer area ends:
                //  - past the next printed question when the writing runs
                //    into it (a dense paper leaves no gap),
                //  - at that question when the writing stops just above it —
                //    the space between two questions *is* the answer box, and
                //    OCR misses the odd line, so guessing "the answer ended
                //    here" from a small gap trims real writing,
                //  - at the last stroke when there is a clear blank strip.
                let bottom: Double
                if let nextTop, strokeEnd > nextTop - printClearance {
                    // The box never crosses the next question's printed line,
                    // however far the writing runs into it. A border drawn
                    // through the question below reads as if the answer area
                    // were both questions at once — the one complaint that
                    // survived every other fix. The student's overflow line is
                    // left outside the outline; the ink still shows it.
                    bottom = nextTop - printClearance
                } else if strokeEnd > floor {
                    bottom = strokeEnd
                } else if floor - strokeEnd <= endTolerance {
                    bottom = floor
                } else {
                    bottom = strokeEnd
                }
                answer.h = max(bottom - answer.minY, minimumAnswerHeight)
            } else if floor >= answer.minY, answer.maxY > floor {
                // No recognised ink to follow: the next printed question is
                // the only thing that says where this answer ends.
                answer.h = max(floor, answer.minY + minimumAnswerHeight) - answer.minY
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

    /// Puts a row of grid cells onto the ink it holds.
    ///
    /// A ticked cell is recognised as "1. C" — the question number and the
    /// answer in one line — so the cell's own rectangle cannot be fitted to it
    /// without also widening the cell into its neighbour. What the line does
    /// know is where the *writing* sits, and a grid is a row of equal cells:
    /// the row moves onto the median of its recognised lines, and every cell
    /// in the row moves with it. Unrecognised cells keep the row's geometry
    /// instead of drifting, and a row with no recognised ink at all is left
    /// alone.
    private static func fitTagRows(
        _ regions: [QuestionRegion],
        blocks: [OCRTextBlock]
    ) -> [QuestionRegion] {
        var result = regions
        var rows: [[Int]] = []
        for index in regions.indices where regions[index].answerBox.w < tagWidth {
            let y = regions[index].answerBox.minY
            if let row = rows.firstIndex(where: {
                abs(regions[$0[0]].answerBox.minY - y) < 0.012
            }) {
                rows[row].append(index)
            } else {
                rows.append([index])
            }
        }

        for row in rows {
            var tops: [Double] = []
            var heights: [Double] = []
            for index in row {
                let box = regions[index].answerBox
                // The line nearest this cell's own row: a grid's rows are a
                // cell apart, and the row above is within a loose tolerance.
                let line = blocks
                    .filter { block in
                        guard block.height > 0, abs(block.y - box.minY) < 0.02
                        else { return false }
                        let overlap = min(block.x + block.width, box.maxX)
                            - max(block.x, box.minX)
                        return overlap > 0.006
                    }
                    .min { abs($0.y - box.minY) < abs($1.y - box.minY) }
                guard let line else { continue }
                tops.append(line.y)
                heights.append(line.height)
            }
            guard !tops.isEmpty else { continue }
            let top = median(tops) - inkPadding
            let height = median(heights) + inkPadding * 2
            for index in row {
                var box = regions[index].answerBox
                box.y = max(top, 0)
                box.h = min(height, 0.2)
                result[index].answerBox = box.clamped()
            }
        }
        return result
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 0
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }

    /// The ink that belongs to this answer: the run of recognised lines that
    /// starts inside the box and continues at handwriting spacing.
    ///
    /// OCR also reads the printed page, so a run stops when the next line is
    /// further away than a line of writing, when it is a full-width line
    /// starting left of everything written so far — the next printed question
    /// — or when it begins at or below that question's own line.
    private static func inkRun(
        below answer: NormalizedBox,
        floor: Double,
        blocks: [OCRTextBlock]
    ) -> (minX: Double, maxX: Double, maxY: Double)? {
        let lines = blocks
            .filter { block in
                guard block.height > 0, block.y < floor else { return false }
                guard block.y >= answer.minY - 0.003 else { return false }
                let overlap = min(block.x + block.width, answer.maxX)
                    - max(block.x, answer.minX)
                return overlap > 0.006
            }
            .sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }

        // The run has to *begin* at this answer. A first recognised line
        // already a gap below the box means OCR did not see the student's ink,
        // and whatever it read further down belongs to the page.
        guard let first = lines.first, first.y <= answer.maxY + lineGap else { return nil }
        var minX = first.x
        var maxX = first.x + first.width
        var runBottom = first.y + first.height
        var previousHeight = first.height

        for line in lines.dropFirst() {
            let reach = max(lineGap, previousHeight * 0.75)
            guard line.y <= runBottom + reach else { break }
            // A wide line that starts left of everything written so far is
            // the printed page, not the student's next line.
            if line.x < minX - 0.01, line.width > printedLineWidth { break }
            minX = min(minX, line.x)
            maxX = max(maxX, line.x + line.width)
            runBottom = max(runBottom, line.y + line.height)
            previousHeight = line.height
        }
        return (minX, maxX, runBottom)
    }
}

import Foundation
import SwiftData

/// Where a mark (tick + score) lands on the paper, computed from OCR ground
/// truth instead of the AI's anchor guess. The AI's coordinates are only a
/// fallback — left unvalidated they put page-2 marks on page 1 and badges in
/// empty space, so placement is deterministic: the question's ref line starts
/// an answer zone, and the mark sits just below the lowest text line inside
/// that zone (the student's last working line, or the question's last printed
/// line when nothing was written).
enum AnchorPlacementService {
    struct Placement: Sendable {
        var pageIndex: Int
        var anchorX: Double
        var anchorY: Double
    }

    // MARK: - Placement

    /// Maps each marked question to a corrected page + anchor, in input order.
    static func place(
        questions: [MarkedQuestion],
        rubric: [ExtractedQuestion],
        ocrPages: [OCRPageResult],
        pageCount: Int,
        layoutMode: LayoutMode
    ) -> [Placement] {
        var blocksByPage: [Int: [OCRTextBlock]] = [:]
        for page in ocrPages {
            blocksByPage[page.pageIndex] = page.blocks.sorted { $0.y < $1.y }
        }

        // Every rubric ref in both printed forms — finds a question's own
        // line and the zone boundary where the next question starts.
        let allRefVariants = Set(rubric.flatMap { refVariants(for: $0.questionRef) })
        let specsByRef = Dictionary(
            rubric.map { (normalized($0.questionRef), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var claimed = Set<String>()
        var placements = Array(
            repeating: Placement(pageIndex: 0, anchorX: 0.5, anchorY: 0.5),
            count: questions.count
        )

        // Longest refs first so "1(a)" claims its line before a bare "1" could.
        for (index, marked) in questions.enumerated().sorted(by: {
            normalized($0.element.questionRef).count > normalized($1.element.questionRef).count
        }) {
            let ref = normalized(marked.questionRef)
            let spec = specsByRef[ref]

            // Page: on the worksheet the answer's page IS the blank paper's
            // page — never trust the model's page guess there. On separate
            // sheets the model's page stands if it is at least in range.
            let page: Int
            switch layoutMode {
            case .onWorksheet:
                page = clampPage(spec?.blankPageIndex ?? marked.pageIndex, pageCount)
            case .separateSheets:
                if marked.pageIndex >= 0, marked.pageIndex < max(pageCount, 1) {
                    page = marked.pageIndex
                } else {
                    page = clampPage(spec?.blankPageIndex ?? marked.pageIndex, pageCount)
                }
            }

            let blocks = blocksByPage[page] ?? []
            let fallback = Placement(
                pageIndex: page,
                anchorX: marked.anchorX,
                anchorY: marked.anchorY
            )

            // The printed question line this mark belongs to.
            guard let refIndex = firstUnclaimedRefLine(in: blocks, page: page, ref: ref, claimed: claimed) else {
                placements[index] = clamped(snapToColumn(fallback, blocks: blocks))
                continue
            }
            claimed.insert("\(page):\(refIndex)")
            let refBlock = blocks[refIndex]

            // Answer zone: from this question's line down to the next
            // question's ref line (any rubric ref, or a printed ref the
            // rubric missed), else the page foot.
            let zoneTop = refBlock.y + refBlock.height
            let zoneBottom = blocks.dropFirst(refIndex + 1).first(where: { block in
                let text = normalized(block.text)
                return allRefVariants.contains { matchesRef(text, ref: $0) }
                    || looksLikePrintedRef(block.text)
            })?.y ?? 0.97

            // Lowest text line inside the zone: the student's last working
            // line, or the question's last printed line when unanswered.
            let inZone = blocks.enumerated().filter { blockIndex, block in
                blockIndex != refIndex
                    && !claimed.contains("\(page):\(blockIndex)")
                    && block.midY > zoneTop && block.midY < zoneBottom
            }
            let lowest = inZone.max { lhs, rhs in lhs.element.midY < rhs.element.midY }

            let anchor: (x: Double, y: Double)
            if let lowest {
                // Trail the answer: to the right of the last line of work,
                // vertically centred on it, so the mark reads as "after the
                // answer" and never spills onto the next question.
                anchor = (
                    x: min(lowest.element.x + lowest.element.width + 0.022, 0.93),
                    y: min(lowest.element.y + lowest.element.height * 0.5, zoneBottom - 0.012)
                )
            } else {
                let zoneHeight = zoneBottom - zoneTop
                anchor = (
                    x: refBlock.x,
                    y: zoneTop + min(0.05, max(0.02, zoneHeight * 0.4))
                )
            }
            placements[index] = clamped(Placement(
                pageIndex: page,
                anchorX: anchor.x,
                anchorY: anchor.y
            ))
        }
        return placements
    }

    // MARK: - Repair

    /// Re-anchors a submission's existing results against the OCR ground
    /// truth. Idempotent — a second pass writes nothing — so the workspace
    /// can call it on every open. The stored anchors act as the fallback for
    /// results that can't be grounded (no ref line found).
    @MainActor
    static func repairAnchors(for submission: Submission, offMain: Bool = false) async {
        let status = submission.status
        guard status != .marking, status != .queued else { return }
        let pageCount = submission.pages.count
        guard pageCount > 0, !submission.results.isEmpty,
              let assignment = submission.assignment else { return }

        let path = submission.localPdfRelativePath
        let directory = FileStorageManager.shared.resolve(path).deletingLastPathComponent()
        let layoutMode = assignment.layoutMode
        let rubric = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }.map { spec in
            ExtractedQuestion(
                questionRef: spec.questionRef,
                blankPageIndex: spec.blankPageIndex,
                anchorX: spec.anchorX,
                anchorY: spec.anchorY,
                questionText: spec.questionText,
                markingCriteria: spec.markingCriteria,
                modelAnswer: spec.modelAnswer,
                maxMark: spec.maxMark
            )
        }

        let results = submission.results
        let marked = results.map { result in
            MarkedQuestion(
                questionRef: result.questionRef,
                pageIndex: result.pageIndex,
                anchorX: result.anchorX,
                anchorY: result.anchorY,
                awardedMark: result.aiMark,
                maxMark: result.maxMark,
                feedback: result.aiFeedback,
                confidence: result.confidence.rawValue
            )
        }
        let compute: @Sendable () -> [Placement] = {
            let ocrPages = LocalOCRService.shared.loadResults(directory: directory, pageCount: pageCount)
            guard !ocrPages.isEmpty else { return [Placement]() }
            return place(
                questions: marked,
                rubric: rubric,
                ocrPages: ocrPages,
                pageCount: pageCount,
                layoutMode: layoutMode
            )
        }
        // The feed pairs this with an immediate region refinement. Keep that
        // pair on the same actor turn so a drag cannot land between the two.
        let placements = offMain ? await Task.detached(priority: .utility, operation: compute).value : compute()

        guard !Task.isCancelled, !submission.isDeleted, submission.localPdfRelativePath == path,
              submission.status != .marking, submission.status != .queued
        else { return }
        for ((result, original), placement) in zip(zip(results, marked), placements) {
            // Edits made while OCR was loading take precedence over repair.
            guard !result.isDeleted, result.questionRef == original.questionRef,
                  result.pageIndex == original.pageIndex, result.anchorX == original.anchorX, result.anchorY == original.anchorY
            else { continue }
            if result.pageIndex != placement.pageIndex { result.pageIndex = placement.pageIndex }
            if abs(result.anchorX - placement.anchorX) > 0.0001 { result.anchorX = placement.anchorX }
            if abs(result.anchorY - placement.anchorY) > 0.0001 { result.anchorY = placement.anchorY }
        }
    }

    // MARK: - Ref matching

    /// "1(a)" → "1(a)": lowercased, spaces dropped, full-width parens and
    /// symbol substitutions folded ("©" → "c").
    private static func normalized(_ text: String) -> String {
        QuestionRef.foldForMatching(text)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func refVariants(for ref: String) -> [String] {
        let base = normalized(ref)
        let stripped = base
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        return stripped == base ? [base] : [base, stripped]
    }

    /// Prefix match on normalized text. "1" matches "1 A 4.0 kg…" but not
    /// "10 N…" (the character after the ref must not be a digit); a ref
    /// ending in ")" always matches its printed line.
    private static func matchesRef(_ blockText: String, ref: String) -> Bool {
        guard blockText.hasPrefix(ref) else { return false }
        if ref.hasSuffix(")") { return true }
        let rest = blockText.dropFirst(ref.count)
        return !(rest.first?.isNumber ?? false)
    }

    private static func firstUnclaimedRefLine(
        in blocks: [OCRTextBlock],
        page: Int,
        ref: String,
        claimed: Set<String>
    ) -> Int? {
        let variants = refVariants(for: ref)
        for (blockIndex, block) in blocks.enumerated()
        where !claimed.contains("\(page):\(blockIndex)") {
            let text = normalized(block.text)
            if variants.contains(where: { matchesRef(text, ref: $0) }) {
                return blockIndex
            }
        }
        return nil
    }

    /// Printed question refs the rubric may have missed — "3(b)", "4." or a
    /// standalone "4" — still bound an answer zone, so a mark can never bleed
    /// into the next question when the extraction came back incomplete.
    ///
    /// **Mirrors `CropBandCalculator` line for line — deliberate duplication,
    /// so change both together.** Numbered working opens exactly like a
    /// numbering line: the old pattern accepted the number and its full stop
    /// alone, so "2. Multiply both sides" ended the answer zone and collapsed
    /// the crop to one line. A real ref is a short token — at most four words
    /// after `(a)`, at most two after `.`/`:`, 40 characters either way —
    /// while a bare number alone on its line always matches. A rubric ref
    /// never reaches this path: `matchesRef` handles it and always bounds.
    private static let genericRefHead = try? NSRegularExpression(
        pattern: "^(\\d{1,2})(\\([a-z]{1,2}\\)|[.:](?!\\d))?"
    )

    static func looksLikePrintedRef(_ text: String) -> Bool {
        let line = foldedLine(text)
        guard !line.isEmpty, let genericRefHead else { return false }
        let range = NSRange(line.startIndex..., in: line)
        guard let match = genericRefHead.firstMatch(in: line, range: range),
              let tokenRange = Range(match.range, in: line)
        else { return false }
        let token = line[tokenRange]
        let tail = line[tokenRange.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "4." / "2" — a number that stands alone on its line is a heading.
        if tail.isEmpty { return true }
        guard tail.count <= 40 else { return false }
        let words = tail.split(whereSeparator: \.isWhitespace).count
        // "(a)" is a rubric sub-ref and can carry its question's opening
        // words; a full stop can only carry a heading's stub.
        return token.contains("(") ? words <= 4 : words <= 2
    }

    /// Case- and compatibility-folded text that keeps its spaces, so a line's
    /// length and word count can still be measured around the ref token.
    /// `normalized` drops spaces and is the wrong tool for that.
    private static func foldedLine(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Fallback snapping

    /// How far a fallback anchor may be pulled to reach a line of text.
    private static let maxSnapDistance = 0.25
    /// Room for the tick drawn just past an answer's last glyph.
    private static let markSlack = 0.03
    /// Half a column: a line whose centre is this close is the same column.
    private static let sameColumnCentre = 0.12

    /// No printed ref line was found for this question, so the model's raw
    /// anchor is all there is. On a dense two-column paper that anchor can sit
    /// over the neighbouring column's answer, so snap it to the nearest line
    /// of text in its own column. Nothing in that column — or nothing within
    /// reach — keeps the clamped guess: a mark that jumps half a page is worse
    /// than one that stays where the model put it.
    private static func snapToColumn(_ placement: Placement, blocks: [OCRTextBlock]) -> Placement {
        guard let nearest = blocks
            .filter({ sameColumn($0, anchorX: placement.anchorX) })
            .min(by: { abs($0.midY - placement.anchorY) < abs($1.midY - placement.anchorY) }),
              abs(nearest.midY - placement.anchorY) <= maxSnapDistance
        else { return placement }
        return Placement(
            pageIndex: placement.pageIndex,
            anchorX: min(nearest.x + nearest.width + 0.022, 0.93),
            anchorY: nearest.midY
        )
    }

    /// A mark is a point, so "horizontal overlap of the narrower width" can
    /// only be all or nothing: the column is the one the anchor falls in, with
    /// a mark's width to spare for the tick drawn past the last glyph. The
    /// centre test catches a mark parked mid-column, away from any line.
    private static func sameColumn(_ block: OCRTextBlock, anchorX: Double) -> Bool {
        let spans = anchorX >= block.x - markSlack
            && anchorX <= block.x + block.width + markSlack
        return spans || abs(block.midX - anchorX) <= sameColumnCentre
    }

    private static func clampPage(_ page: Int, _ pageCount: Int) -> Int {
        guard pageCount > 0 else { return max(page, 0) }
        return Swift.min(Swift.max(page, 0), pageCount - 1)
    }

    private static func clamped(_ placement: Placement) -> Placement {
        Placement(
            pageIndex: placement.pageIndex,
            anchorX: min(max(placement.anchorX, 0.03), 0.97),
            anchorY: min(max(placement.anchorY, 0.03), 0.97)
        )
    }
}

private extension OCRTextBlock {
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }
}

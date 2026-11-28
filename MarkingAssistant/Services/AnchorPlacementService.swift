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
    struct Placement {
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
                placements[index] = clamped(fallback)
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
    static func repairAnchors(for submission: Submission) {
        let status = submission.status
        guard status != .marking, status != .queued else { return }
        let pageCount = submission.pages.count
        guard pageCount > 0, !submission.results.isEmpty,
              let assignment = submission.assignment else { return }

        let directory = FileStorageManager.shared.resolve(submission.localPdfRelativePath).deletingLastPathComponent()
        let ocrPages = LocalOCRService.shared.loadResults(directory: directory, pageCount: pageCount)
        guard !ocrPages.isEmpty else { return }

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

        let marked = submission.results.map { result in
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
        let placements = place(
            questions: marked,
            rubric: rubric,
            ocrPages: ocrPages,
            pageCount: pageCount,
            layoutMode: assignment.layoutMode
        )

        for (result, placement) in zip(submission.results, placements) {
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
    private static let genericRefPattern = try? NSRegularExpression(
        pattern: "^(\\d{1,2}\\([a-z]{1,2}\\)|\\d{1,2}[.:](?!\\d)|\\d{1,2}$)"
    )

    private static func looksLikePrintedRef(_ blockText: String) -> Bool {
        guard let genericRefPattern else { return false }
        let text = normalized(blockText)
        let range = NSRange(text.startIndex..., in: text)
        return genericRefPattern.firstMatch(in: text, range: range) != nil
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
    var midY: Double { y + height / 2 }
}

import CoreGraphics
import Foundation

/// The one call that turns a grading response into drawable geometry.
///
/// Highlights first, because the score column and the notes both need to know
/// where an answer ended up. Score boxes next, because notes avoid them. Notes
/// last. Each engine sorts its own input, so this type only routes data: no
/// ordering decisions are made twice.
enum PageLayoutCoordinator {
    static func resolve(
        pageIndex: Int,
        grading: AIGradingResult,
        blocks: [GroundedBlock],
        anchors: [QuestionAnchor],
        ink: InkMaskGrid
    ) -> ResolvedPageLayout {
        let pageAnchors = anchors.filter { $0.pageIndex == pageIndex }
        let anchoredIDs = Set(pageAnchors.map(\.questionID))
        // A page with no anchors at all (an old import, a single-page paper)
        // still gets its marks: fall back to every graded question.
        let questions = anchoredIDs.isEmpty
            ? grading.questions
            : grading.questions.filter { anchoredIDs.contains($0.questionID) }

        let highlights = HighlightLayoutEngine.resolve(
            questions: questions,
            blocks: blocks,
            ink: ink,
            pageIndex: pageIndex
        )

        var highlightByQuestion: [String: ResolvedHighlight] = [:]
        for highlight in highlights where highlightByQuestion[highlight.questionID] == nil {
            highlightByQuestion[highlight.questionID] = highlight
        }
        var questionByID: [String: GradedQuestion] = [:]
        for question in questions where questionByID[question.questionID] == nil {
            questionByID[question.questionID] = question
        }

        let scoreRequests = pageAnchors.map { anchor -> ScoreBoxLayoutEngine.Request in
            let question = questionByID[anchor.questionID]
            let highlight = highlightByQuestion[anchor.questionID]
            return ScoreBoxLayoutEngine.Request(
                questionID: anchor.questionID,
                canonicalIndex: anchor.canonicalIndex,
                awardedMarks: question?.awardedMarks ?? 0,
                maxMarks: question?.maxMarks ?? 0,
                anchorY: anchor.anchorRect.midY,
                highlightRightEdge: highlight.map { CGPoint(x: $0.rect.maxX, y: $0.rect.midY) }
            )
        }
        let scoreBoxes = ScoreBoxLayoutEngine.resolve(
            requests: scoreRequests,
            pageIndex: pageIndex
        )

        var noteRequests: [NotePlacementEngine.Request] = []
        for question in questions {
            for (index, highlight) in question.highlights.enumerated() {
                guard let note = highlight.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !note.isEmpty else { continue }
                let target = highlights.first {
                    $0.questionID == question.questionID && $0.verdict == highlight.verdict
                }?.rect
                    ?? highlightByQuestion[question.questionID]?.rect
                    ?? pageAnchors.first { $0.questionID == question.questionID }?.anchorRect
                guard let target else { continue }
                noteRequests.append(
                    NotePlacementEngine.Request(
                        id: question.questionID + "-note-" + String(index),
                        text: note,
                        verdict: highlight.verdict,
                        targetHighlightRect: target,
                        questionID: question.questionID
                    )
                )
            }
        }
        let notes = NotePlacementEngine.resolve(
            requests: noteRequests,
            ink: ink,
            occupied: scoreBoxes.map(\.rect),
            pageIndex: pageIndex
        )

        return ResolvedPageLayout(
            pageIndex: pageIndex,
            highlights: highlights,
            scoreBoxes: scoreBoxes,
            notes: notes
        )
    }
}

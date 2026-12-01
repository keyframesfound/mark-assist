import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// Three defects found by review before the layout layer was wired in. Each
/// one would have re-created a user-visible complaint on the first real page.
final class LayoutRegressionTests: XCTestCase {

    private func block(_ id: String, x: CGFloat, y: CGFloat, w: CGFloat = 0.3, h: CGFloat = 0.03) -> GroundedBlock {
        GroundedBlock(
            id: id,
            pageIndex: 0,
            rect: NormalizedRect(x: x, y: y, width: w, height: h),
            readingOrderIndex: 0,
            inkDensity: 0.2
        )
    }

    // MARK: 1 — a partial-credit answer drew three stacked boxes

    func testAPartialAnswerDrawsGreenAndRedOnlyNotAPartialBoxOnTop() {
        let question = GradedQuestion(
            questionID: "Q2",
            awardedMarks: 1.5,
            maxMarks: 3,
            verdict: .partial,
            evidenceBlockIDs: ["B7", "B8"],
            highlights: [
                GradedHighlight(verdict: .correct, evidenceBlockIDs: ["B7"], note: nil),
                GradedHighlight(verdict: .incorrect, evidenceBlockIDs: ["B8"], note: "Sign error."),
            ]
        )

        let highlights = HighlightLayoutEngine.resolve(
            questions: [question],
            blocks: [
                block("B7", x: 0.2, y: 0.20),
                block("B8", x: 0.2, y: 0.26),
            ],
            ink: InkMaskGrid.blank(pageIndex: 0),
            pageIndex: 0
        )

        XCTAssertEqual(highlights.count, 2, "the question-level verdict must not add a third box")
        XCTAssertEqual(Set(highlights.map(\.verdict)), [.correct, .incorrect])
        XCTAssertFalse(highlights.contains { $0.verdict == .partial })
    }

    func testAQuestionWithNoBreakdownStillDrawsFromItsEvidence() {
        let question = GradedQuestion(
            questionID: "Q3",
            awardedMarks: 0,
            maxMarks: 2,
            verdict: .incorrect,
            evidenceBlockIDs: ["B9"]
        )

        let highlights = HighlightLayoutEngine.resolve(
            questions: [question],
            blocks: [block("B9", x: 0.2, y: 0.4)],
            ink: InkMaskGrid.blank(pageIndex: 0),
            pageIndex: 0
        )

        XCTAssertEqual(highlights.count, 1, "with no per-answer detail the question's evidence is the fallback")
        XCTAssertEqual(highlights.first?.verdict, .incorrect)
    }

    // MARK: 2 — the leader line ran through the middle of the writing

    func testTheLeaderStartsOnTheEdgeOfTheAnswerNotItsCentre() {
        let target = NormalizedRect(x: 0.10, y: 0.40, width: 0.30, height: 0.04)
        let note = NormalizedRect(x: 0.60, y: 0.40, width: 0.20, height: 0.05)

        guard let leader = NotePlacementEngine.leaderEndpoints(target: target, note: note) else {
            return XCTFail("a note this far from its answer needs a leader")
        }

        // The start must sit on the side facing the note, not in the middle of
        // the student's handwriting.
        XCTAssertEqual(leader.start.x, target.maxX, accuracy: 0.0001)
        XCTAssertNotEqual(leader.start.x, target.midX, accuracy: 0.0001)
        // And the end must sit on the note's facing edge.
        XCTAssertEqual(leader.end.x, note.minX, accuracy: 0.0001)
    }

    func testANoteBesideItsAnswerNeedsNoLeader() {
        let target = NormalizedRect(x: 0.10, y: 0.40, width: 0.30, height: 0.04)
        let note = NormalizedRect(x: 0.405, y: 0.40, width: 0.20, height: 0.05)

        XCTAssertNil(NotePlacementEngine.leaderEndpoints(target: target, note: note))
    }

    // MARK: 3 — four slots were not enough, and one of them entered the gutter

    func testCandidatesSearchMoreThanFourPlacesAroundTheAnswer() {
        let target = NormalizedRect(x: 0.20, y: 0.40, width: 0.35, height: 0.06)
        let size = CGSize(width: 0.20, height: 0.05)

        let candidates = NotePlacementEngine.candidateRects(for: target, size: size)

        XCTAssertGreaterThanOrEqual(candidates.count, 24)
    }

    func testNoCandidateEverReachesTheScoreGutter() {
        // An answer that runs to the page edge: every beside-candidate would
        // previously be clamped to the page and drawn under the marks column.
        let target = NormalizedRect(x: 0.30, y: 0.40, width: 0.60, height: 0.06)
        let size = CGSize(width: 0.22, height: 0.05)

        for candidate in NotePlacementEngine.candidateRects(for: target, size: size) {
            XCTAssertLessThanOrEqual(
                candidate.maxX,
                NotePlacementEngine.gutterLimit + 0.0001,
                "candidate \(candidate) would sit under the score boxes"
            )
            XCTAssertGreaterThanOrEqual(candidate.minX, -0.0001)
        }
    }

    func testCandidatesStillStayOnThePageVertically() {
        let target = NormalizedRect(x: 0.2, y: 0.02, width: 0.3, height: 0.04)
        let size = CGSize(width: 0.2, height: 0.05)

        for candidate in NotePlacementEngine.candidateRects(for: target, size: size) {
            XCTAssertGreaterThanOrEqual(candidate.minY, -0.0001)
            XCTAssertLessThanOrEqual(candidate.maxY, 1.0001)
        }
    }
}

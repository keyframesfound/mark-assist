import XCTest
@testable import MarkingAssistant

/// Vision boxes are the primary crop source now; these pin down the band and
/// anchor math so a bad API response can only ever fall back, never frame the
/// wrong answer.
final class QuestionRegionTests: XCTestCase {
    private func region(
        _ ref: String = "1(a)",
        questionY: Double = 0.10,
        questionH: Double = 0.04,
        answerY: Double = 0.18,
        answerH: Double = 0.06
    ) -> QuestionRegion {
        QuestionRegion(
            questionRef: ref,
            questionBox: NormalizedBox(x: 0.08, y: questionY, w: 0.84, h: questionH),
            answerBox: NormalizedBox(x: 0.10, y: answerY, w: 0.55, h: answerH)
        )
    }

    func testBoxMustBeOnThePage() {
        XCTAssertTrue(NormalizedBox(x: 0.1, y: 0.1, w: 0.5, h: 0.1).isPlausible)
        XCTAssertFalse(NormalizedBox(x: 0.95, y: 0.1, w: 0.2, h: 0.1).isPlausible,
                       "A box running off the page is a bad read")
        XCTAssertFalse(NormalizedBox(x: 0.1, y: 0.1, w: 0.001, h: 0.1).isPlausible)
        XCTAssertFalse(NormalizedBox(x: 0.0, y: 0.0, w: 1.0, h: 1.0).isPlausible,
                       "A whole-page box tells us nothing about the answer")
    }

    func testBandHoldsTheQuestionNumberAndTheAnswer() {
        let band = CropBandCalculator.band(for: region(), nextQuestionTop: nil)

        XCTAssertLessThanOrEqual(band.top, 0.10, "The printed question must be in frame")
        XCTAssertGreaterThanOrEqual(band.bottom, 0.24, "The answer and its mark must be in frame")
        XCTAssertTrue(band.sawLabel)
    }

    func testBandStopsBeforeTheNextQuestion() {
        let band = CropBandCalculator.band(for: region(), nextQuestionTop: 0.30)

        XCTAssertLessThanOrEqual(band.bottom, 0.30)
        XCTAssertGreaterThan(band.bottom, 0.18)
    }

    func testNextQuestionIsTheNearestPrintedRefBelow() {
        let regions = [
            region("1(a)", questionY: 0.10),
            region("1(b)", questionY: 0.30),
            region("2(a)", questionY: 0.55),
        ]
        XCTAssertEqual(
            CropBandCalculator.nextQuestionTop(for: "1(a)", in: regions) ?? -1,
            0.30,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            CropBandCalculator.nextQuestionTop(for: "1(b)", in: regions) ?? -1,
            0.55,
            accuracy: 0.0001
        )
        XCTAssertNil(CropBandCalculator.nextQuestionTop(for: "2(a)", in: regions))
    }

    func testSignatureChangesWhenTheRubricChanges() {
        let a = QuestionRegionSet.signature(for: ["1(a)", "1(b)"])
        let b = QuestionRegionSet.signature(for: ["1(a)", "2(a)"])
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, QuestionRegionSet.signature(for: [" 1(a) ", "1(b)"]))
    }

    func testSignatureIgnoresTheOrderTheCallerAsksIn() {
        // The whole-paper view, the feed and the anchor pass each ask with a
        // different slice/order of the same rubric. They must agree on one
        // cache key or every open pays for a new vision pass.
        let a = QuestionRegionSet.signature(for: ["1(b)", "1(a)", "2(a)"])
        let b = QuestionRegionSet.signature(for: ["2(a)", "1(a)", "1(b)"])
        XCTAssertEqual(a, b)
    }

    // MARK: Anchoring

    @MainActor
    func testAnchoringMovesABackfilledMarkIntoTheAnswerBox() {
        let assignment = Assignment(title: "Test", maxTotal: 10)
        let submission = Submission(
            studentName: "Student",
            originalFilename: "Student.pdf",
            localPdfRelativePath: "test.pdf",
            status: .needsReview
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)

        let result = QuestionResult(
            questionRef: "1(a)",
            questionSpecId: UUID(), // backfilled from the rubric
            pageIndex: 0,
            anchorX: 0.50,
            anchorY: 0.60,
            aiMark: 0,
            maxMark: 3,
            aiFeedback: ""
        )
        result.submission = submission
        submission.results.append(result)

        let changed = QuestionRegionAnchoring.apply([0: ["1(a)": region()]], to: submission)

        XCTAssertTrue(changed)
        XCTAssertEqual(result.anchorX, 0.662, accuracy: 0.0001, "Right of the answer's box")
        XCTAssertEqual(result.anchorY, 0.21, accuracy: 0.0001, "Level with the answer")
    }

    @MainActor
    func testAnchoringLeavesAMarkThatIsAlreadyBesideTheAnswer() {
        let assignment = Assignment(title: "Test", maxTotal: 10)
        let submission = Submission(
            studentName: "Student",
            originalFilename: "Student.pdf",
            localPdfRelativePath: "test.pdf",
            status: .needsReview
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)

        let result = QuestionResult(
            questionRef: "1(a)",
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.66,
            anchorY: 0.21,
            aiMark: 2,
            maxMark: 3,
            aiFeedback: ""
        )
        result.submission = submission
        submission.results.append(result)

        let changed = QuestionRegionAnchoring.apply([0: ["1(a)": region()]], to: submission)

        XCTAssertFalse(changed)
        XCTAssertEqual(result.anchorX, 0.66, accuracy: 0.0001)
        XCTAssertEqual(result.anchorY, 0.21, accuracy: 0.0001)
    }
}

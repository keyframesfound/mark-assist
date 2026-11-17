import XCTest
@testable import MarkingAssistant

/// A paper is finished only when every question in the rubric has been
/// decided. Counting the rows that happen to exist made half-marked papers
/// look reviewed and hid questions the model never returned.
final class SubmissionProgressTests: XCTestCase {
    private func makeAssignment(refs: [(ref: String, page: Int, max: Double)]) -> Assignment {
        let assignment = Assignment(title: "Test", maxTotal: 10, schemeStatus: .ready)
        for (index, item) in refs.enumerated() {
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: item.ref,
                blankPageIndex: item.page,
                anchorX: 0.2,
                anchorY: 0.1 + Double(index) * 0.1,
                questionText: "Question \(item.ref)",
                markingCriteria: "",
                modelAnswer: "",
                maxMark: item.max
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
        return assignment
    }

    @discardableResult
    private func addResult(
        to submission: Submission,
        ref: String,
        state: QuestionResultState,
        ai: Double = 1,
        final: Double = 0,
        hand: Bool = false
    ) -> QuestionResult {
        let result = QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.2,
            anchorY: 0.1,
            aiMark: ai,
            maxMark: 3,
            aiFeedback: "",
            state: state,
            finalMark: final
        )
        result.markedByHand = hand
        result.submission = submission
        submission.results.append(result)
        return result
    }

    private func makeSubmission(
        _ assignment: Assignment,
        name: String = "Student",
        status: SubmissionStatus = .needsReview,
        pages: Int = 1
    ) -> Submission {
        let submission = Submission(
            studentName: name,
            originalFilename: "\(name).pdf",
            localPdfRelativePath: "test.pdf",
            status: status
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)
        for index in 0..<pages {
            let page = SubmissionPage(
                pageIndex: index,
                imageRelativePath: "page_\(index).jpg",
                width: 1000,
                height: 1400
            )
            page.submission = submission
            submission.pages.append(page)
        }
        return submission
    }

    // MARK: Completion

    func testPartialRowsAreNotComplete() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .confirmed, final: 2, hand: true)

        XCTAssertFalse(
            SubmissionProgress.isComplete(submission),
            "Two questions in the rubric, one decided — the paper is not finished"
        )
    }

    func testEveryRubricQuestionDecidedIsComplete() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .confirmed, final: 2, hand: true)
        addResult(to: submission, ref: "2", state: .rejected, ai: 0, final: 1, hand: true)

        XCTAssertTrue(SubmissionProgress.isComplete(submission))
    }

    func testDeclinedQuestionDoesNotCompleteAPaper() {
        let assignment = makeAssignment(refs: [("1", 0, 2)])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .rejected, final: 0, hand: false)

        XCTAssertFalse(
            SubmissionProgress.isComplete(submission),
            "Declined is not marked: it waits for the teacher's ink"
        )
    }

    func testNoRubricFallsBackToTheRowsThatExist() {
        let assignment = makeAssignment(refs: [])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .confirmed, final: 2, hand: true)

        XCTAssertTrue(SubmissionProgress.isComplete(submission))
    }

    // MARK: Status reconciliation

    func testReviewedWithMissingQuestionsGoesBackToNeedsReview() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment, status: .reviewed)
        addResult(to: submission, ref: "1", state: .confirmed, final: 2, hand: true)

        XCTAssertTrue(SubmissionProgress.reconcile(submission))
        XCTAssertEqual(submission.status, .needsReview)
    }

    func testCompleteNeedsReviewBecomesReviewedWithATotal() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .confirmed, final: 2, hand: true)
        addResult(to: submission, ref: "2", state: .confirmed, final: 1, hand: true)

        XCTAssertTrue(SubmissionProgress.reconcile(submission))
        XCTAssertEqual(submission.status, .reviewed)
        XCTAssertEqual(submission.totalFinalMark, 3)
    }

    func testQueuedAndExportedPapersAreLeftAlone() {
        let assignment = makeAssignment(refs: [("1", 0, 2)])
        let queued = makeSubmission(assignment, name: "Queued", status: .queued)
        addResult(to: queued, ref: "1", state: .confirmed, final: 2, hand: true)

        let exported = makeSubmission(assignment, name: "Exported", status: .exported)
        addResult(to: exported, ref: "1", state: .confirmed, final: 2, hand: true)

        XCTAssertFalse(SubmissionProgress.reconcile(queued))
        XCTAssertEqual(queued.status, .queued)

        XCTAssertFalse(SubmissionProgress.reconcile(exported))
        XCTAssertEqual(exported.status, .exported)
    }

    // MARK: Backfill

    func testBackfillGivesAnOmittedQuestionARow() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 1, 3)])
        let submission = makeSubmission(assignment, pages: 2)
        addResult(to: submission, ref: "1", state: .suggested, ai: 2)

        let added = SubmissionProgress.backfillMissingResults(in: submission)

        XCTAssertEqual(added, 1)
        let missing = submission.results.first { $0.questionRef == "2" }
        XCTAssertNotNil(missing)
        XCTAssertEqual(missing?.state, .suggested)
        XCTAssertEqual(missing?.aiMark, 0)
        XCTAssertEqual(missing?.pageIndex, 1)
        XCTAssertFalse(
            SubmissionProgress.isComplete(submission),
            "The filled-in question still needs a decision"
        )
    }

    func testBackfillIsIdempotent() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment)
        addResult(to: submission, ref: "1", state: .suggested, ai: 2)

        XCTAssertEqual(SubmissionProgress.backfillMissingResults(in: submission), 1)
        XCTAssertEqual(SubmissionProgress.backfillMissingResults(in: submission), 0)
        XCTAssertEqual(submission.results.count, 2)
    }

    func testBackfillLeavesQueuedPapersAlone() {
        let assignment = makeAssignment(refs: [("1", 0, 2), ("2", 0, 2)])
        let submission = makeSubmission(assignment, status: .queued, pages: 2)

        XCTAssertEqual(SubmissionProgress.backfillMissingResults(in: submission), 0)
        XCTAssertTrue(submission.results.isEmpty, "The queue owns unmarked papers")
    }
}

import XCTest
@testable import MarkingAssistant

/// Refs that entered before symbols were folded must heal when the assignment
/// opens — without the lowercasing that used to turn a seeded "A1" into "a1".
final class QuestionRefRepairTests: XCTestCase {
    private func makeAssignment(refs: [String]) -> Assignment {
        let assignment = Assignment(title: "Test", maxTotal: 10, schemeStatus: .ready)
        for (index, ref) in refs.enumerated() {
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: ref,
                blankPageIndex: 0,
                anchorX: 0.2,
                anchorY: 0.1 + Double(index) * 0.1,
                questionText: "Question \(ref)",
                markingCriteria: "",
                modelAnswer: "",
                maxMark: 1
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
        return assignment
    }

    private func makeCrop(refs: [String]) -> QuestionCrop {
        QuestionCrop(
            questionRefs: refs,
            segments: [
                CropSegment(pageIndex: 0, x: 0.1, y: 0.1, width: 0.8, height: 0.2)
            ]
        )
    }

    @discardableResult
    private func makeSubmission(_ assignment: Assignment, refs: [String]) -> Submission {
        let submission = Submission(
            studentName: "Student",
            originalFilename: "Student.pdf",
            localPdfRelativePath: "test.pdf",
            status: .needsReview
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)
        for (index, ref) in refs.enumerated() {
            let result = QuestionResult(
                questionRef: ref,
                questionSpecId: nil,
                pageIndex: 0,
                anchorX: 0.2,
                anchorY: 0.1 + Double(index) * 0.1,
                aiMark: 1,
                maxMark: 1,
                aiFeedback: "",
                state: .suggested,
                finalMark: 0
            )
            result.submission = submission
            submission.results.append(result)
        }
        return submission
    }

    // MARK: repairSymbols

    func testRepairSymbolsFoldsCopyrightOnSpecsCropsAndResults() {
        let assignment = makeAssignment(refs: ["©️", "1(a)"])
        assignment.crops = [makeCrop(refs: ["©️", "1(a)"])]
        let submission = makeSubmission(assignment, refs: ["©️", "1(a)"])

        XCTAssertTrue(QuestionRefRepair.repairSymbols(assignment))

        let refs = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
        XCTAssertEqual(refs, ["c", "1(a)"])
        XCTAssertEqual(assignment.crops[0].questionRefs, ["c", "1(a)"])
        XCTAssertEqual(submission.results.map(\.questionRef), ["c", "1(a)"])
    }

    func testRepairSymbolsLeavesPlainRefsAlone() {
        let assignment = makeAssignment(refs: ["A1", "1(a)", "2(b)(i)"])
        assignment.crops = [makeCrop(refs: ["A1", "1(a)", "2(b)(i)"])]
        let submission = makeSubmission(assignment, refs: ["A1", "1(a)", "2(b)(i)"])

        XCTAssertFalse(QuestionRefRepair.repairSymbols(assignment))

        let refs = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
        XCTAssertEqual(refs, ["A1", "1(a)", "2(b)(i)"])
        XCTAssertEqual(assignment.crops[0].questionRefs, ["A1", "1(a)", "2(b)(i)"])
        XCTAssertEqual(submission.results.map(\.questionRef), ["A1", "1(a)", "2(b)(i)"])
    }

    func testRepairSymbolsSeparatesCollapsedRows() {
        let assignment = makeAssignment(refs: ["©", "c"])
        let submission = makeSubmission(assignment, refs: ["©", "c"])

        XCTAssertTrue(QuestionRefRepair.repairSymbols(assignment))

        let refs = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
        XCTAssertEqual(refs, ["c", "c-2"])
        XCTAssertEqual(submission.results.map(\.questionRef), ["c", "c-2"])
    }

    func testRepairSymbolsIsIdempotent() {
        let assignment = makeAssignment(refs: ["©", "c", "A1"])
        assignment.crops = [makeCrop(refs: ["©", "A1"])]
        let submission = makeSubmission(assignment, refs: ["©", "A1"])

        XCTAssertTrue(QuestionRefRepair.repairSymbols(assignment))
        let specsAfterFirstRun = assignment.questionSpecs.map(\.questionRef).sorted()
        let cropsAfterFirstRun = assignment.crops[0].questionRefs
        let resultsAfterFirstRun = submission.results.map(\.questionRef)

        XCTAssertFalse(QuestionRefRepair.repairSymbols(assignment))
        XCTAssertEqual(assignment.questionSpecs.map(\.questionRef).sorted(), specsAfterFirstRun)
        XCTAssertEqual(assignment.crops[0].questionRefs, cropsAfterFirstRun)
        XCTAssertEqual(submission.results.map(\.questionRef), resultsAfterFirstRun)
    }

    // MARK: canonicalise

    func testCanonicaliseLeavesCasedCropsAndResultsAlone() {
        let assignment = makeAssignment(refs: ["A1", "1(a)"])
        assignment.crops = [makeCrop(refs: ["A1", "1(a)"])]
        let submission = makeSubmission(assignment, refs: ["A1", "1(a)"])

        XCTAssertFalse(QuestionRefRepair.canonicalise(assignment))
        XCTAssertEqual(assignment.crops[0].questionRefs, ["A1", "1(a)"])
        XCTAssertEqual(submission.results.map(\.questionRef), ["A1", "1(a)"])
    }

    func testCanonicaliseLeavesCasedRefsAloneWhileFoldingSymbols() {
        let assignment = makeAssignment(refs: ["A1", "©"])

        XCTAssertTrue(QuestionRefRepair.canonicalise(assignment))

        let refs = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
        XCTAssertEqual(refs, ["A1", "c"])

        XCTAssertFalse(QuestionRefRepair.canonicalise(assignment))
    }
}

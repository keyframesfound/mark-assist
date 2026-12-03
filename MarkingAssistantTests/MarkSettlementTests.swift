import XCTest
@testable import MarkingAssistant

/// Ink settles a mark: a number written in a score box is the score. A merged
/// run shares one box, so one number stands for the whole run.
final class MarkSettlementTests: XCTestCase {
    private func result(_ ref: String, max: Double = 1, state: QuestionResultState = .suggested) -> QuestionResult {
        QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.1,
            anchorY: 0.2,
            aiMark: max,
            maxMark: max,
            aiFeedback: "",
            state: state
        )
    }

    /// Three one-mark answers under one box: "2" means the first two right.
    func testARunTakesTheNumberInTheOrderThePaperPrintsIt() {
        let run = [result("A1"), result("A2"), result("A3")]
        XCTAssertTrue(MarkSettlement.applyWrittenRun(2, to: run))
        XCTAssertEqual(run.map(\.finalMark), [1, 1, 0])
        XCTAssertEqual(run.map(\.state), [.confirmed, .confirmed, .confirmed])
        XCTAssertTrue(run.allSatisfy { $0.markedByNumber })
    }

    func testAFullRunNumberMarksEveryMember() {
        let run = [result("B1"), result("B2")]
        XCTAssertTrue(MarkSettlement.applyWrittenRun(2, to: run))
        XCTAssertEqual(run.map(\.finalMark), [1, 1])
    }

    /// A number past the run's total is ink the recogniser misread. Leaving
    /// the run alone is better than inventing marks the teacher never wrote.
    func testANumberLargerThanTheRunIsIgnored() {
        let run = [result("C1"), result("C2")]
        XCTAssertFalse(MarkSettlement.applyWrittenRun(5, to: run))
        XCTAssertEqual(run.map(\.finalMark), [0, 0])
        XCTAssertEqual(run.map(\.state), [.suggested, .suggested])
    }

    /// Members need not carry the same maximum: the number fills each in turn.
    func testAMixedRunIsFilledFromTheFront() {
        let run = [result("D1", max: 2), result("D2", max: 1)]
        XCTAssertTrue(MarkSettlement.applyWrittenRun(2.5, to: run))
        XCTAssertEqual(run.map(\.finalMark), [2, 0.5])
    }

    func testAnEmptyRunIsIgnored() {
        XCTAssertFalse(MarkSettlement.applyWrittenRun(1, to: []))
    }
}

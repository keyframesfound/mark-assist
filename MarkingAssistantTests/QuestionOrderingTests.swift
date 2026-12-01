import XCTest
@testable import MarkingAssistant

/// Question references are the page's own labels, so ordering has to match how
/// the paper numbers them, not how a string sort happens to read them.
final class QuestionOrderingTests: XCTestCase {
    func testNumbersSortNumericallyNotLexically() {
        XCTAssertEqual(
            QuestionOrdering.sortedReferences(["10", "2", "1", "3"]),
            ["1", "2", "3", "10"]
        )
    }

    func testPlainPartComesBeforeItsSubParts() {
        XCTAssertEqual(
            QuestionOrdering.sortedReferences(["2b", "2", "2a"]),
            ["2", "2a", "2b"]
        )
        XCTAssertEqual(
            QuestionOrdering.sortedReferences(["17", "16(b)", "16", "16(a)"]),
            ["16", "16(a)", "16(b)", "17"]
        )
    }

    func testOrderingIsCaseInsensitive() {
        XCTAssertEqual(QuestionOrdering.compare("2A", "2a"), 0)
        XCTAssertEqual(QuestionOrdering.sortedReferences(["2B", "2a"]), ["2a", "2B"])
    }

    func testTokensSplitDigitsFromLabels() {
        XCTAssertEqual(
            QuestionOrdering.tokens(for: "16(a)(ii)"),
            [.number(16), .text("(a)(ii)")]
        )
        XCTAssertEqual(QuestionOrdering.tokens(for: "Q7"), [.text("q"), .number(7)])
    }

    func testCompareReportsDirection() {
        XCTAssertEqual(QuestionOrdering.compare("1", "2"), -1)
        XCTAssertEqual(QuestionOrdering.compare("2", "1"), 1)
        XCTAssertEqual(QuestionOrdering.compare("1", "1"), 0)
        XCTAssertTrue(QuestionOrdering.isOrderedBefore("2a", "2b"))
        XCTAssertFalse(QuestionOrdering.isOrderedBefore("2b", "2a"))
    }

    func testEqualKeysKeepTheirArrivalOrder() {
        let items = [
            (id: "first", ref: "2"),
            (id: "second", ref: "2"),
            (id: "third", ref: "1"),
            (id: "fourth", ref: "2A"),
        ]

        let sorted = QuestionOrdering.sorted(items, by: { $0.ref })

        XCTAssertEqual(sorted.map(\.id), ["third", "first", "second", "fourth"])
    }
}

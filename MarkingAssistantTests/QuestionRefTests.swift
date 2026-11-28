import XCTest
@testable import MarkingAssistant

/// Refs are identifiers. The paper prints "(C)", iOS writes "©", a model can
/// return either — all three must name the same rubric row.
final class QuestionRefTests: XCTestCase {
    func testBracketedLetterIsStoredAsItsCharacter() {
        XCTAssertEqual(QuestionRef.canonical("(C)"), "c")
        XCTAssertEqual(QuestionRef.canonical("(c)"), "c")
        XCTAssertEqual(QuestionRef.canonical(" (b) "), "b")
    }

    func testCopyrightSymbolBecomesTheLetter() {
        XCTAssertEqual(QuestionRef.canonical("©"), "c")
        XCTAssertEqual(QuestionRef.canonical("©️"), "c")
        XCTAssertEqual(QuestionRef.canonical(" © "), "c")
        XCTAssertEqual(QuestionRef.canonical("（Ｃ）"), "c")
        XCTAssertEqual(QuestionRef.canonical("ⓒ"), "c")
    }

    func testRegisteredAndTrademarkSymbols() {
        XCTAssertEqual(QuestionRef.canonical("(R)"), "r")
        XCTAssertEqual(QuestionRef.canonical("®"), "r")
        XCTAssertEqual(QuestionRef.canonical("(TM)"), "tm")
    }

    func testExistingRefsAreUnchanged() {
        XCTAssertEqual(QuestionRef.canonical("1(a)"), "1(a)")
        XCTAssertEqual(QuestionRef.canonical("2(b)(i)"), "2(b)(i)")
        XCTAssertEqual(QuestionRef.canonical("3.1"), "3.1")
        XCTAssertEqual(QuestionRef.canonical("1（a）"), "1(a)")
        XCTAssertEqual(QuestionRef.canonical("2."), "2")
    }

    func testEmptyAndSymbolOnlyRefsComeBackEmpty() {
        XCTAssertEqual(QuestionRef.canonical(""), "")
        XCTAssertEqual(QuestionRef.canonical("🏀"), "")
    }

    func testTypingCorrectsTheSymbolButNotTheBrackets() {
        XCTAssertEqual(QuestionRef.typing("(C)"), "(C)")
        XCTAssertEqual(QuestionRef.typing("©️"), "c")
        XCTAssertEqual(QuestionRef.typing("(c"), "(c")
    }

    func testKeyFoldsSpellingsTogether() {
        XCTAssertEqual(QuestionRef.key("1(a)"), QuestionRef.key("1a"))
        XCTAssertEqual(QuestionRef.key("©"), "c")
        XCTAssertEqual(QuestionRef.key("（１Ａ）"), "1a")
    }

    func testResolveUsesTheRubricsOwnSpelling() {
        XCTAssertEqual(QuestionRef.resolve("©", among: ["1(a)", "c"]), "c")
        XCTAssertEqual(QuestionRef.resolve("1a", among: ["1(a)"]), "1(a)")
        XCTAssertEqual(QuestionRef.resolve("2(b)", among: ["1(a)"]), "2(b)")
    }

    func testUniqueRefsSeparateCollisions() {
        XCTAssertEqual(QuestionRef.uniqueRefs(for: ["c", "©"]), ["c", "c-2"])
        XCTAssertEqual(QuestionRef.uniqueRefs(for: ["", "1(a)"]), ["q1", "1(a)"])
        XCTAssertEqual(QuestionRef.uniqueRefs(for: ["1(a)", "1(b)"]), ["1(a)", "1(b)"])
    }

    // MARK: Display

    func testDisplayPreservesCaseAndBrackets() {
        XCTAssertEqual(QuestionRef.display("A1"), "A1")
        XCTAssertEqual(QuestionRef.display("2(b)(i)"), "2(b)(i)")
        XCTAssertEqual(QuestionRef.display("1(B)"), "1(B)")
        XCTAssertEqual(QuestionRef.display("3.1"), "3.1")
    }

    func testDisplayFoldsEveryCopyrightSpelling() {
        XCTAssertEqual(QuestionRef.display("©"), "c")
        XCTAssertEqual(QuestionRef.display("©\u{FE0F}"), "c")
        XCTAssertEqual(QuestionRef.display(" © "), "c")
        XCTAssertEqual(QuestionRef.display("（Ｃ）"), "(C)")
        XCTAssertEqual(QuestionRef.display("(C)"), "(C)")
    }

    func testDisplayIsIdempotent() {
        for raw in ["A1", "2(b)(i)", "©", "©\u{FE0F}", " © ", "（Ｃ）", "(C)"] {
            let once = QuestionRef.display(raw)
            XCTAssertEqual(QuestionRef.display(once), once, "display must be idempotent for \(raw)")
        }
    }

    func testDisplayPinsTheUIIdentifierContract() {
        XCTAssertEqual("scoreBox-" + QuestionRef.display("A1"), "scoreBox-A1")
        XCTAssertEqual("scoreBox-" + QuestionRef.display("(C)"), "scoreBox-(C)")
    }

    // MARK: Case-preserving canonicalisation

    func testCanonicalCasePreservingKeepsTheRubricsCasing() {
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("A1"), "A1")
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("1(B)"), "1(B)")
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("2(b)(i)"), "2(b)(i)")
    }

    func testCanonicalCasePreservingStillFoldsSymbols() {
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("(C)"), "c")
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("©️"), "c")
        XCTAssertEqual(QuestionRef.canonicalCasePreserving("（Ｃ）"), "c")
        XCTAssertEqual(QuestionRef.canonicalCasePreserving(" © "), "c")
    }

    func testUniqueRefsCasePreservingSeparatesCollapsedRows() {
        XCTAssertEqual(QuestionRef.uniqueRefsCasePreserving(for: ["©", "c"]), ["c", "c-2"])
        XCTAssertEqual(QuestionRef.uniqueRefsCasePreserving(for: ["A1", "2(b)(i)"]), ["A1", "2(b)(i)"])
        XCTAssertEqual(QuestionRef.uniqueRefsCasePreserving(for: ["", "1(a)"]), ["q1", "1(a)"])
    }

    func testMatchingFoldLeavesOCRTextAlone() {
        XCTAssertEqual(QuestionRef.foldForMatching(" （Ｃ） "), "(c)")
        XCTAssertEqual(QuestionRef.foldForMatching("1(A) Answer"), "1(a)answer")
    }
}

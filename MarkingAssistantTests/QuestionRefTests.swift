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

    func testMatchingFoldLeavesOCRTextAlone() {
        XCTAssertEqual(QuestionRef.foldForMatching(" （Ｃ） "), "(c)")
        XCTAssertEqual(QuestionRef.foldForMatching("1(A) Answer"), "1(a)answer")
    }
}

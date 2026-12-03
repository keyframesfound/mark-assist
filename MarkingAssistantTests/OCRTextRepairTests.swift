import XCTest
@testable import MarkingAssistant

final class OCRTextRepairTests: XCTestCase {
    // MARK: - The repair

    func testALoneCyrillicCapitalBecomesTheLatinAnswer() {
        // Vision answers three of the fifteen cells on the pilot sheet with
        // the Cyrillic letter. It looks identical and it is not the answer.
        XCTAssertEqual(OCRTextRepair.repair("9. А"), "9. A")
        XCTAssertEqual(OCRTextRepair.repair("6.А"), "6.A")
        XCTAssertEqual(OCRTextRepair.repair("13. А)"), "13. A)")
    }

    func testTheRepairLeavesRealWordsAndLabelsAlone() {
        XCTAssertEqual(OCRTextRepair.repair("(a) Identify TWO health problems"), "(a) Identify TWO health problems")
        XCTAssertEqual(OCRTextRepair.repair("Naming the file"), "Naming the file")
        // A Traditional Chinese line is what this app also recognises; the
        // lookalikes inside it are the paper's own characters.
        XCTAssertEqual(OCRTextRepair.repair("圖書館資訊"), "圖書館資訊")
    }

    func testABlockKeepsItsGeometryWhenItsTextIsRepaired() {
        let block = OCRTextBlock(text: "8. О", x: 0.66, y: 0.11, width: 0.05, height: 0.024)
        XCTAssertEqual(block.repaired.text, "8. O")
        XCTAssertEqual(block.repaired.x, 0.66)
        XCTAssertEqual(block.repaired.width, 0.05)
    }

    func testTheMarkingPromptReadsHandwritingFromTheImage() {
        let page = PagePayload(
            pageIndex: 0,
            jpegBase64: "",
            ocrFullText: "",
            ocrBlocks: [OCRTextBlock(text: "1. (", x: 0.09, y: 0.11, width: 0.05, height: 0.024)]
        )
        let prompt = AIMarkingPrompts.marking(
            studentPages: [page],
            layoutMode: "on_worksheet",
            rubric: [],
            profileMarkdown: "",
            feedbackLanguage: "English",
            studentName: "Test",
            paperLanguage: .english
        )
        XCTAssertFalse(prompt.user.contains("OCR COORDINATE MAP"))
        XCTAssertFalse(prompt.user.contains("[0.09"))
        XCTAssertTrue(prompt.system.contains("directly from the page images"))
        XCTAssertTrue(prompt.system.contains("without inferring the choice from the answer key"))
    }
}

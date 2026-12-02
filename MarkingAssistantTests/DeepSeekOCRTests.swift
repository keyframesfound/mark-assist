import XCTest
@testable import MarkingAssistant

/// Vision is a good geometry engine and a poor reader on this material. These
/// pin the two things that keep its text out of the marking prompt's way: the
/// repair that undoes its lookalike letters, and the transcript section that
/// hands the model a reading it can trust.
final class DeepSeekOCRTests: XCTestCase {

    // MARK: - The wire

    func testThePageTextIsTakenFromTheFirstPage() throws {
        let json = """
        {"id":"ocr-1","object":"ocr.result","created":1,"purpose":"text_recognition",        "page_count":1,"pages":[{"index":0,"text":"  1. C  2. D  ","finish_reason":"stop"}],        "usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}
        """
        let text = try DeepSeekOCRService.transcript(from: Data(json.utf8))
        XCTAssertEqual(text, "1. C  2. D")
    }

    func testATruncatedPageStillYieldsItsText() throws {
        // 'length' means the model ran out of output, not that the page was
        // rejected: what it did read is still better than the on-device guess.
        let json = """
        {"pages":[{"index":0,"text":"(a) Identify TWO health problems","finish_reason":"length"}]}
        """
        let text = try DeepSeekOCRService.transcript(from: Data(json.utf8))
        XCTAssertEqual(text, "(a) Identify TWO health problems")
    }

    func testAPageWithNoTextIsAnError() {
        let json = """
        {"pages":[{"index":0,"text":"   ","finish_reason":"stop"}]}
        """
        XCTAssertThrowsError(try DeepSeekOCRService.transcript(from: Data(json.utf8)))
    }

    func testAPayloadFromSomewhereElseIsAnError() {
        XCTAssertThrowsError(try DeepSeekOCRService.transcript(from: Data("{\"error\":\"rate limited\"}".utf8)))
    }

    func testTheBodyCarriesThePurposeAndThePage() {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let body = DeepSeekOCRService.multipartBody(
            jpeg: jpeg,
            boundary: "BOUND",
            filename: "page_3.jpg"
        )
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"purpose\""))
        XCTAssertTrue(text.contains("text_recognition"))
        XCTAssertTrue(text.contains("filename=\"page_3.jpg\""))
        XCTAssertTrue(text.contains("Content-Type: image/jpeg"))
        XCTAssertTrue(text.hasSuffix("--BOUND--\r\n"))
        XCTAssertTrue(body.range(of: jpeg) != nil, "the bytes have to travel, not just their length")
    }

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

    // MARK: - The prompt

    func testTheTranscriptSectionNamesEachPageAndSkipsTheSilentOnes() {
        let pages = [
            PagePayload(pageIndex: 0, jpegBase64: "", ocrFullText: "", ocrBlocks: [], transcript: "1. C 2. D"),
            PagePayload(pageIndex: 1, jpegBase64: "", ocrFullText: "", ocrBlocks: [], transcript: "  "),
            PagePayload(pageIndex: 2, jpegBase64: "", ocrFullText: "", ocrBlocks: [], transcript: "(a) eye strain"),
        ]
        let section = MarkingPayload.transcriptSection(for: pages)
        XCTAssertTrue(section.contains("PAGE 0:\n1. C 2. D"))
        XCTAssertFalse(section.contains("PAGE 1:"))
        XCTAssertTrue(section.contains("PAGE 2:\n(a) eye strain"))
    }

    func testNoTranscriptSaysSoRatherThanLookingEmpty() {
        let page = PagePayload(pageIndex: 0, jpegBase64: "", ocrFullText: "", ocrBlocks: [])
        XCTAssertEqual(
            MarkingPayload.transcriptSection(for: [page]),
            "(no transcript available — read the page images)"
        )
    }

    func testTheMarkingPromptTellsTheModelWhichSourceWins() {
        let page = PagePayload(
            pageIndex: 0,
            jpegBase64: "",
            ocrFullText: "",
            ocrBlocks: [OCRTextBlock(text: "1. (", x: 0.09, y: 0.11, width: 0.05, height: 0.024)],
            transcript: "1. C"
        )
        let prompt = AIMarkingPrompts.marking(
            studentPages: [page],
            layoutMode: "on_worksheet",
            rubric: [],
            profileMarkdown: "",
            feedbackLanguage: "English",
            studentName: "Test"
        )
        XCTAssertTrue(prompt.user.contains("STUDENT PAGE TRANSCRIPT:\nPAGE 0:\n1. C"))
        // The on-device coordinate map is no longer sent for handwriting: it
        // is unreliable there, and handing it over invited the model to spend
        // its budget reasoning about positions instead of the answer.
        XCTAssertFalse(prompt.user.contains("OCR COORDINATE MAP"))
        XCTAssertFalse(prompt.user.contains("[0.09"))
        XCTAssertTrue(prompt.system.contains("Positions are not your job"))
        XCTAssertTrue(prompt.system.contains("must never be inferred from"))
    }
}

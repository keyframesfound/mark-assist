import XCTest
@testable import MarkingAssistant

final class ProviderCompletionTests: XCTestCase {
    func testGeminiReturnsAnswerPartsWithoutThoughts() throws {
        let data = Data(#"{"candidates":[{"content":{"parts":[{"thought":true,"text":"Thinking."},{"text":"hello "},{"text":"world"}]},"finishReason":"STOP"}]}"#.utf8)
        let answer = try GeminiMarkingProvider.answer(in: data, model: "gemini-test")
        XCTAssertEqual(answer, "hello world")
    }

    func testGeminiRejectsATruncatedAnswerEvenWhenItIncludesText() {
        let data = Data(#"{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}"#.utf8)
        XCTAssertThrowsError(try GeminiMarkingProvider.answer(in: data, model: "gemini-test")) {
            guard case ProviderError.outputTruncated(let model) = $0 else {
                return XCTFail("Expected truncation, got \($0)")
            }
            XCTAssertEqual(model, "gemini-test")
        }
    }

    func testGeminiExplainsABlockedRequest() {
        let data = Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8)
        XCTAssertThrowsError(try GeminiMarkingProvider.answer(in: data, model: "gemini-test")) {
            guard case ProviderError.safetyBlocked = $0 else {
                return XCTFail("Expected a blocked response, got \($0)")
            }
        }
    }
}

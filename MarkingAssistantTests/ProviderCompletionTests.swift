import XCTest
@testable import MarkingAssistant

/// Reasoning models return their working in `reasoning_content` and can leave
/// `content` empty when the output budget runs out. The decoder must not call
/// that "unreadable JSON" — the retry spent the same budget and the paper
/// failed for good.
final class ProviderCompletionTests: XCTestCase {

    private func body(content: String?, reasoning: String? = nil, finish: String? = "stop") -> Data {
        var message: [String: Any] = [:]
        if let content { message["content"] = content }
        if let reasoning { message["reasoning_content"] = reasoning }
        var choice: [String: Any] = ["message": message]
        if let finish { choice["finish_reason"] = finish }
        return try! JSONSerialization.data(withJSONObject: ["choices": [choice]])
    }

    func testPlainContentIsReturnedUnchanged() throws {
        let json = "{\"regions\":[]}"
        XCTAssertEqual(
            try OpenAICompatibleProvider.answer(in: body(content: json), model: "deepseek-chat"),
            json
        )
    }

    func testAnEmptyAnswerWithATruncatedReasonIsReportedAsSuch() {
        // Real shape from deepseek-flash at a 2,000-token budget: 7,470
        // characters of reasoning, content empty, finish_reason length.
        let data = body(content: "", reasoning: "We need strict JSON. So maybe the image height is 1460? Wait the", finish: "length")

        XCTAssertThrowsError(try OpenAICompatibleProvider.answer(in: data, model: "deepseek-flash")) { error in
            guard case AIProviderError.outputTruncated(let model) = error else {
                return XCTFail("expected outputTruncated, got \(error)")
            }
            XCTAssertEqual(model, "deepseek-flash")
        }
    }

    func testACompleteObjectLeftInTheReasoningIsSalvaged() throws {
        let reasoning = """
        Planning the boxes…
        {"regions":[{"question_ref":"1(a)","question_box":{"x":0.15,"y":0.07,"w":0.75,"h":0.03},"answer_box":{"x":0.15,"y":0.11,"w":0.75,"h":0.03}}]}
        Done.
        """
        let data = body(content: "", reasoning: reasoning, finish: "length")

        let answer = try OpenAICompatibleProvider.answer(in: data, model: "deepseek-flash")
        XCTAssertTrue(answer.hasPrefix("{\"regions\""))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(answer.utf8)))
    }

    func testAnEmptyAnswerWithNoReasoningIsAnEmptyResponse() {
        let data = body(content: "   ", reasoning: nil, finish: "stop")

        XCTAssertThrowsError(try OpenAICompatibleProvider.answer(in: data, model: "deepseek-chat")) { error in
            guard case AIProviderError.emptyResponse = error else {
                return XCTFail("expected emptyResponse, got \(error)")
            }
        }
    }

    func testBracesInProseDoNotBecomeAnAnswer() {
        XCTAssertNil(OpenAICompatibleProvider.trailingJSONObject(in: "the set { 1, 2, 3 } is not an object"))
        XCTAssertNil(OpenAICompatibleProvider.trailingJSONObject(in: nil))
        XCTAssertEqual(
            OpenAICompatibleProvider.trailingJSONObject(in: "think {not json} then {\"ok\":true}"),
            "{\"ok\":true}"
        )
    }
}

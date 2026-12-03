import XCTest
@testable import MarkingAssistant

/// What the app is allowed to do with a model's grading output.
///
/// Two quiet failures are pinned here. A provider that rejects the page
/// images must fail loudly — a text-only retry still returns plausible marks,
/// so nothing downstream can tell that handwriting was never read. And a row
/// the model returns is not a row yet: the rubric decides which questions
/// exist and what each one is out of.
final class GradingOutputValidationTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        StubURLProtocol.handler = nil
    }

    // MARK: Vision rejection classification

    func testAnImageProblemInA400BodyCountsAsAVisionRejection() {
        XCTAssertTrue(GeminiMarkingProvider.isImageRejection(
            status: 400,
            body: #"{"error":{"message":"This model does not support image input"}}"#
        ))
        XCTAssertTrue(GeminiMarkingProvider.isImageRejection(
            status: 400,
            body: #"{"error":{"message":"Vision is not enabled for this model"}}"#
        ))
        XCTAssertTrue(GeminiMarkingProvider.isImageRejection(
            status: 400,
            body: #"{"error":{"message":"Unsupported media type"}}"#
        ))
        XCTAssertTrue(GeminiMarkingProvider.isImageRejection(
            status: 400,
            body: #"{"error":{"message":"bad content type for part"}}"#
        ))
        XCTAssertTrue(GeminiMarkingProvider.isImageRejection(
            status: 400,
            body: #"{"error":{"message":"multimodal input is unavailable"}}"#
        ))
        XCTAssertTrue(
            GeminiMarkingProvider.isImageRejection(status: 400, body: "IMAGE parts are not allowed"),
            "The check must ignore case — providers do not agree on capitals"
        )
    }

    func testOtherBadRequestsAreNotVisionRejections() {
        XCTAssertFalse(
            GeminiMarkingProvider.isImageRejection(
                status: 400,
                body: #"{"error":{"message":"Model Not Exist"}}"#
            ),
            "A wrong model name must not be reported as a rejected page image"
        )
        XCTAssertFalse(GeminiMarkingProvider.isImageRejection(status: 400, body: ""))
        XCTAssertFalse(GeminiMarkingProvider.isImageRejection(status: 400, body: #"{"error":"invalid json"}"#))
    }

    func testOnlyA400CanBeAVisionRejection() {
        for status in [401, 403, 404, 429, 500, 503] {
            XCTAssertFalse(
                GeminiMarkingProvider.isImageRejection(status: status, body: "image input rejected"),
                "\(status) keeps its own meaning"
            )
        }
    }

    func testImageRejectionTellsTheTeacherToTryAFreshPDF() {
        let message = ProviderError.imageRejected.errorDescription ?? ""
        XCTAssertTrue(message.localizedCaseInsensitiveContains("page image"))
        XCTAssertTrue(
            message.localizedCaseInsensitiveContains("fresh PDF"),
            "The message should offer a recovery action"
        )
    }

    // MARK: The request is never stripped of its pages

    func testARejectedImageFailsWithoutATextOnlyRetry() async throws {
        var requestCount = 0
        var carriedImage = false
        StubURLProtocol.handler = { request in
            requestCount += 1
            let body = try XCTUnwrap(request.httpBody ?? Self.bodyStream(request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try XCTUnwrap(json["contents"] as? [[String: Any]])
            let parts = messages.compactMap { $0["parts"] as? [[String: Any]] }.flatMap { $0 }
            carriedImage = parts.contains { $0["inline_data"] != nil }

            let http = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 400,
                    httpVersion: nil,
                    headerFields: nil
                )
            )
            return (http, Data(#"{"error":{"message":"image input is not supported by this model"}}"#.utf8))
        }

        let provider = GeminiMarkingProvider(
            config: Self.geminiConfig(),
            session: Self.stubSession(),
            isConsentGranted: { true }
        )

        do {
            _ = try await provider.markSubmission(
                studentPages: [
                    PagePayload(pageIndex: 0, jpegBase64: "aGVsbG8=", ocrFullText: "1(a) 5", ocrBlocks: []),
                ],
                layoutMode: "on_worksheet",
                rubric: [
                    ExtractedQuestion(
                        questionRef: "1(a)",
                        blankPageIndex: 0,
                        anchorX: 0.5,
                        anchorY: 0.5,
                        questionText: "Q",
                        markingCriteria: "1M, 1A",
                        modelAnswer: "",
                        maxMark: 2
                    ),
                ],
                profileMarkdown: "",
                feedbackLanguage: "en",
                studentName: "Ali",
                paperLanguage: .english
            )
            XCTFail("A rejected image must not be graded from text alone")
        } catch let error as ProviderError {
            guard case .imageRejected = error else {
                return XCTFail("Expected a vision rejection, got \(error)")
            }
        }

        XCTAssertEqual(requestCount, 1, "One rejection is the answer; a retry hides it")
        XCTAssertTrue(carriedImage, "The only request must still carry the page")
    }

    func testANonImage400NeverSurfacesProviderResponseText() async throws {
        StubURLProtocol.handler = { request in
            let http = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 400,
                    httpVersion: nil,
                    headerFields: nil
                )
            )
            return (http, Data(#"{"error":{"message":"Model Not Exist"}}"#.utf8))
        }

        let provider = GeminiMarkingProvider(
            config: Self.geminiConfig(),
            session: Self.stubSession(),
            isConsentGranted: { true }
        )

        do {
            _ = try await provider.markSubmission(
                studentPages: [
                    PagePayload(pageIndex: 0, jpegBase64: "aGVsbG8=", ocrFullText: "", ocrBlocks: []),
                ],
                layoutMode: "on_worksheet",
                rubric: [],
                profileMarkdown: "",
                feedbackLanguage: "en",
                studentName: "Ali",
                paperLanguage: .english
            )
            XCTFail("A 400 that is not about images must fail the paper")
        } catch let error as ProviderError {
            guard case .http(let status, let detail) = error else {
                return XCTFail("Expected an HTTP failure, got \(error)")
            }
            XCTAssertEqual(status, 400)
            XCTAssertTrue(detail.isEmpty)
        }
    }

    // MARK: Grading output validation

    func testAnUnknownQuestionRefIsDroppedInsteadOfBecomingAPhantomRow() {
        let rubric = [Self.spec("1(a)", maxMark: 3)]
        let graded = MarkingQueueActor.validated([Self.mark("9(z)", awarded: 2, max: 3)], rubric: rubric)
        XCTAssertTrue(graded.isEmpty, "A ref the rubric does not have has no row to belong to")
    }

    func testAnAwardedMarkIsClampedToTheRubricsCeiling() {
        let rubric = [Self.spec("2(b)", maxMark: 4)]
        let graded = MarkingQueueActor.validated(
            [Self.mark("2(b)", awarded: 7, max: 5)],
            rubric: rubric
        )
        XCTAssertEqual(graded.count, 1)
        XCTAssertEqual(graded.first?.awardedMark, 4, "7 out of 4 is not a mark")
        XCTAssertEqual(graded.first?.maxMark, 4, "The rubric's max wins over the model's")
    }

    func testANegativeMarkCannotSubtractFromThePaper() {
        let rubric = [Self.spec("3", maxMark: 2)]
        let graded = MarkingQueueActor.validated([Self.mark("3", awarded: -1, max: 2)], rubric: rubric)
        XCTAssertEqual(graded.first?.awardedMark, 0)
    }

    func testTheRubricSpellingOfARefIsKept() {
        let rubric = [Self.spec("1(a)", maxMark: 2)]
        let graded = MarkingQueueActor.validated([Self.mark("1A", awarded: 1, max: 2)], rubric: rubric)
        XCTAssertEqual(graded.first?.questionRef, "1(a)", "Rows must point at the rubric row they marked")
    }

    func testDuplicateAliasesCannotAwardAMarkTwice() {
        let rubric = [Self.spec("1(a)", maxMark: 2)]
        let graded = MarkingQueueActor.validated(
            [Self.mark("1(a)", awarded: 1, max: 2), Self.mark("1A", awarded: 1, max: 2)],
            rubric: rubric
        )
        XCTAssertEqual(graded.map(\.awardedMark), [1])
    }

    func testConflictingAliasesLeaveTheQuestionForManualReview() {
        let rubric = [Self.spec("1(a)", maxMark: 2)]
        let graded = MarkingQueueActor.validated(
            [Self.mark("1(a)", awarded: 1, max: 2), Self.mark("1A", awarded: 2, max: 2)],
            rubric: rubric
        )
        XCTAssertTrue(graded.isEmpty)
    }

    func testMissingRubricQuestionsAreLeftToTheBackfillPass() {
        let rubric = [Self.spec("1(a)", maxMark: 2), Self.spec("1(b)", maxMark: 2)]
        let graded = MarkingQueueActor.validated([Self.mark("1(a)", awarded: 2, max: 2)], rubric: rubric)
        XCTAssertEqual(graded.count, 1, "Filling in a skipped question is the backfill pass's job")
        XCTAssertEqual(graded.first?.questionRef, "1(a)")
    }

    func testAnAssignmentWithNoRubricPassesTheRowsThrough() {
        let model = [Self.mark("1(a)", awarded: 5, max: 6)]
        let graded = MarkingQueueActor.validated(model, rubric: [])
        XCTAssertEqual(graded, model, "There is nothing to validate against, so nothing is dropped")
    }

    // MARK: Helpers

    private static func geminiConfig() -> AIProviderConfig {
        AIProviderConfig(model: .quality, apiKey: "gemini-test-key")
    }

    private static func spec(_ ref: String, maxMark: Double) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: 0,
            anchorX: 0.2,
            anchorY: 0.2,
            questionText: "Q \(ref)",
            markingCriteria: "1M, 1A",
            modelAnswer: "",
            maxMark: maxMark
        )
    }

    private static func mark(_ ref: String, awarded: Double, max: Double) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: 0,
            anchorX: 0.5,
            anchorY: 0.5,
            awardedMark: awarded,
            maxMark: max,
            feedback: "Checked.",
            confidence: "high"
        )
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func bodyStream(_ request: URLRequest) -> Data? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while true {
            let read = stream.read(buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

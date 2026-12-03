import XCTest
@testable import MarkingAssistant

final class AIProviderTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        StubURLProtocol.handler = nil
    }

    func testGeminiModelPreferenceSurvivesUpgrade() {
        let defaults = UserDefaults.standard
        let modelKey = "aiProvider.model.gemini"
        let old = defaults.object(forKey: modelKey)
        defer { defaults.set(old, forKey: modelKey) }

        defaults.removeObject(forKey: modelKey)
        XCTAssertEqual(AIProviderSettings.model(for: .gemini), .quality)
        defaults.set("gemini-2.5-flash", forKey: modelKey)
        XCTAssertEqual(AIProviderSettings.model(for: .gemini), .quality)
        defaults.set("gemini-2.5-flash-lite", forKey: modelKey)
        XCTAssertEqual(AIProviderSettings.model(for: .gemini), .economy)
        AIProviderSettings.setModel(.quality, for: .gemini)
        XCTAssertEqual(defaults.string(forKey: modelKey), "gemini-3.8-flash")
    }

    // MARK: Gemini transport

    func testGeminiRequestShapeAndResponseDecoding() async throws {
        let markingJSON = """
        {"questions":[{"question_ref":"1(a)","page_index":0,"anchor_x":0.5,"anchor_y":0.5,\
        "awarded_mark":2.0,"max_mark":2.0,"feedback":"Correct.","confidence":"high","selected_option":""}],\
        "overall_comment":"Solid."}
        """
        let responseData = try JSONSerialization.data(withJSONObject: [
            "candidates": [["content": ["parts": [["text": markingJSON]]]]],
        ])

        var capturedPath: String?
        var capturedQuery: [String: String] = [:]
        var capturedAPIKeyHeader: String?
        StubURLProtocol.handler = { request in
            capturedPath = request.url?.path
            capturedAPIKeyHeader = request.value(forHTTPHeaderField: "x-goog-api-key")
            let components = request.url.flatMap {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)
            }
            for item in components?.queryItems ?? [] {
                capturedQuery[item.name] = item.value
            }

            let body = try XCTUnwrap(request.httpBody ?? Self.readBodyStream(request))
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            XCTAssertNotNil(json["systemInstruction"], "Gemini needs its system instruction")
            let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
            let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
            XCTAssertTrue(
                parts.contains { $0["inline_data"] != nil },
                "Page images travel as inline_data parts"
            )
            // The cached prefix (profile + rubric) is always present, so the
            // student prompt is not necessarily the first text part.
            let textParts = parts.compactMap { $0["text"] as? String }
            XCTAssertTrue(textParts.contains { $0.contains("STUDENT: Ali") })
            let generation = try XCTUnwrap(json["generationConfig"] as? [String: Any])
            XCTAssertEqual(generation["responseMimeType"] as? String, "application/json")
            XCTAssertEqual(generation["maxOutputTokens"] as? Int, 32768)
            XCTAssertNil(generation["temperature"])
            let thinking = try XCTUnwrap(generation["thinkingConfig"] as? [String: String])
            XCTAssertEqual(thinking["thinkingLevel"], "high")
            let schema = try XCTUnwrap(generation["responseJsonSchema"] as? [String: Any])
            XCTAssertEqual(schema["required"] as? [String], ["overall_comment", "questions"])

            let http = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )
            )
            return (http, responseData)
        }

        let providerConfig = AIProviderConfig(
            model: .quality,
            apiKey: "AIza" + String(repeating: "d", count: 28)
        )
        let provider = GeminiMarkingProvider(config: providerConfig, session: Self.stubSession(), isConsentGranted: { true })

        let output = try await provider.markSubmission(
            studentPages: [
                PagePayload(pageIndex: 0, jpegBase64: "aGVsbG8=", ocrFullText: "", ocrBlocks: []),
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

        XCTAssertEqual(output.questions.first?.questionRef, "1(a)")
        XCTAssertEqual(output.questions.first?.awardedMark, 2)
        XCTAssertEqual(output.questions.first?.selectedOption, "")
        XCTAssertEqual(output.overallComment, "Solid.")
        XCTAssertEqual(capturedPath, "/v1beta/models/gemini-3.8-flash:generateContent")
        XCTAssertEqual(capturedAPIKeyHeader, providerConfig.apiKey)
        XCTAssertNil(capturedQuery["key"], "The key must not travel in the URL")
    }

    func testGeminiRejectsAnUnauthorisedKeyWithoutRetrying() async throws {
        var requests = 0
        StubURLProtocol.handler = { request in
            requests += 1
            let http = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 401,
                    httpVersion: nil,
                    headerFields: nil
                )
            )
            return (http, Data(#"{"error":"bad key"}"#.utf8))
        }

        let providerConfig = AIProviderConfig(
            model: .quality,
            apiKey: "AIza" + String(repeating: "e", count: 28)
        )
        let provider = GeminiMarkingProvider(config: providerConfig, session: Self.stubSession(), isConsentGranted: { true })

        do {
            _ = try await provider.markSubmission(
                studentPages: [],
                layoutMode: "on_worksheet",
                rubric: [],
                profileMarkdown: "",
                feedbackLanguage: "en",
                studentName: "Ali",
                paperLanguage: .english
            )
            XCTFail("A 401 must not be treated as success")
        } catch let error as ProviderError {
            guard case .http(let status, _) = error else {
                return XCTFail("Expected an HTTP failure, got \(error)")
            }
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(requests, 1, "A bad key fails the same way however often it is sent")
    }

    func testPreviousProviderConsentCannotAuthorizeGemini() {
        let defaults = UserDefaults.standard
        let keys = ["aiConsent.v1", "aiConsent.v2.deepseek", "aiConsent.v2.gemini"]
        let original = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) } }

        AIConsent.revoke(for: .gemini)
        defaults.set(true, forKey: keys[0])
        defaults.set(true, forKey: keys[1])
        XCTAssertFalse(AIConsent.isGranted(for: .gemini, destination: AIProviderSettings.googleBaseURL))
        defaults.set(true, forKey: keys[2])
        XCTAssertTrue(AIConsent.isGranted(for: .gemini, destination: AIProviderSettings.googleBaseURL))
        AIConsent.revoke(for: .gemini)
        XCTAssertFalse(AIConsent.isGranted(for: .gemini, destination: AIProviderSettings.googleBaseURL))
    }

    func testConnectionTestUsesNoPaperAndWorksBeforeConsent() async throws {
        var requests = 0
        StubURLProtocol.handler = { request in
            requests += 1
            let body = try XCTUnwrap(request.httpBody ?? Self.readBodyStream(request))
            let text = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(text.contains("Connection test."))
            XCTAssertFalse(text.contains("inline_data"))
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(url.path.contains("gemini-3.5-flash-lite"))
            let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (http, Data(#"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#.utf8))
        }
        let provider = GeminiMarkingProvider(
            config: AIProviderConfig(model: .economy, apiKey: "test-key"),
            session: Self.stubSession(),
            isConsentGranted: { false }
        )
        let result = try await provider.verifyConnection()
        XCTAssertTrue(result.contains("3.5 Flash-Lite"))
        XCTAssertEqual(requests, 1)

        do {
            _ = try await provider.normaliseScheme(blankPages: [], schemePages: [], paperLanguage: .english)
            XCTFail("Rubric extraction requires Gemini consent")
        } catch ProviderError.consentRequired {}
        XCTAssertEqual(requests, 1)
    }

    func testSayoUsesItsDocumentedModelAndSendsImagesWithTheTeachersKey() async throws {
        let baseURL = "https://sayo-ai-gateway.vercel.app/"
        let destination = try XCTUnwrap(AIProviderSettings.chatEndpoint(for: baseURL))
        XCTAssertEqual(destination.absoluteString, "https://sayo-ai-gateway.vercel.app/v1/chat/completions")
        let modelID = AIProviderSettings.modelID(for: .custom, model: .quality, destination: destination)
        XCTAssertEqual(modelID, "google/gemini-3.8-flash")
        XCTAssertEqual(
            AIProviderSettings.modelID(for: .custom, model: .economy, destination: destination),
            "google/gemini-2.5-flash"
        )
        let config = AIProviderConfig(
            model: .quality, apiKey: "teachers-gateway-key", connection: .custom,
            destination: destination, gatewayModelID: modelID
        )
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url, destination)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer teachers-gateway-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-goog-api-key"))
            let data = try XCTUnwrap(request.httpBody ?? Self.readBodyStream(request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, modelID)
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
            XCTAssertTrue(parts.contains { ($0["image_url"] as? [String: String])?["url"] == "data:image/jpeg;base64,aGVsbG8=" })
            let format = try XCTUnwrap(body["response_format"] as? [String: Any])
            XCTAssertEqual(format["type"] as? String, "json_schema")
            let http = try XCTUnwrap(HTTPURLResponse(url: destination, statusCode: 200, httpVersion: nil, headerFields: nil))
            let answer = #"{"questions":[{"question_ref":"1","page_index":0,"anchor_x":0.5,"anchor_y":0.5,"awarded_mark":1,"max_mark":1,"feedback":"Chose C.","confidence":"high","selected_option":"C"}],"overall_comment":""}"#
            let completion = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": answer], "finish_reason": "stop"]]
            ])
            return (http, completion)
        }

        let provider = GeminiMarkingProvider(config: config, session: Self.stubSession(), isConsentGranted: { true })
        let output = try await provider.markSubmission(
            studentPages: [PagePayload(pageIndex: 0, jpegBase64: "aGVsbG8=", ocrFullText: "", ocrBlocks: [])],
            layoutMode: "on_worksheet", rubric: [], profileMarkdown: "", feedbackLanguage: "English",
            studentName: "Fixture", paperLanguage: .english
        )
        XCTAssertEqual(output.questions.first?.selectedOption, "C")
    }

    func testGatewayConsentAndKeyAreScopedToTheConfiguredEndpoint() throws {
        let first = try XCTUnwrap(AIProviderSettings.chatEndpoint(for: "https://first.example.invalid/v1"))
        let second = try XCTUnwrap(AIProviderSettings.chatEndpoint(for: "https://second.example.invalid/v1"))
        XCTAssertNil(AIProviderSettings.chatEndpoint(for: "http://first.example.invalid/v1"))
        XCTAssertNil(AIProviderSettings.chatEndpoint(for: "https://first.example.invalid/v1?key=abc"))
        defer { AIKeyStore.clear(for: .custom, destination: first) }
        try AIKeyStore.save("my-gateway-key", for: .custom, destination: first)
        AIConsent.grant(for: .custom, destination: first)
        XCTAssertEqual(AIKeyStore.key(for: .custom, destination: first), "my-gateway-key")
        XCTAssertNil(AIKeyStore.key(for: .custom, destination: second))
        XCTAssertTrue(AIConsent.isGranted(for: .custom, destination: first))
        XCTAssertFalse(AIConsent.isGranted(for: .custom, destination: second))
    }

    func testGatewayFallbackStillRequiresAKnownMultipleChoiceSelection() async throws {
        let destination = try XCTUnwrap(AIProviderSettings.chatEndpoint(for: "https://relay.example.invalid/v1"))
        var requests = 0
        StubURLProtocol.handler = { request in
            requests += 1
            let first = requests == 1
            let data = try XCTUnwrap(request.httpBody ?? Self.readBodyStream(request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["response_format"] != nil, first)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: destination, statusCode: first ? 400 : 200, httpVersion: nil, headerFields: nil
            ))
            if first { return (response, Data(#"{"error":"response_format is unsupported"}"#.utf8)) }
            let mark = #"{"questions":[{"question_ref":"1","page_index":0,"anchor_x":0.5,"anchor_y":0.5,"awarded_mark":1,"max_mark":1,"feedback":"Correct.","confidence":"high"}],"overall_comment":""}"#
            let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": mark]]]])
            return (response, completion)
        }
        let provider = GeminiMarkingProvider(
            config: AIProviderConfig(model: .quality, apiKey: "test-key", connection: .custom, destination: destination),
            session: Self.stubSession(),
            isConsentGranted: { true }
        )
        let rubric = [ExtractedQuestion(
            questionRef: "1", blankPageIndex: 0, anchorX: 0.5, anchorY: 0.5, questionText: "Question",
            markingCriteria: "C earns one mark.", modelAnswer: "C", maxMark: 1
        )]
        do {
            _ = try await provider.markSubmission(
                studentPages: [], layoutMode: "on_worksheet", rubric: rubric, profileMarkdown: "",
                feedbackLanguage: "English", studentName: "Fixture", paperLanguage: .english
            )
            XCTFail("A gateway fallback still needs a selected option for keyed questions")
        } catch ProviderError.badJSON {}
        XCTAssertEqual(requests, 2)
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func readBodyStream(_ request: URLRequest) -> Data? {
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

/// Intercepts URLSession traffic so the Gemini request can be inspected and a
/// canned response returned without a network.
final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

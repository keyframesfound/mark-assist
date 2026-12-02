import XCTest
@testable import MarkingAssistant

/// Provider choice, per-provider credentials, consent and the Gemini wire
/// format. These are the parts that differ between providers, so they are
/// pinned here rather than inferred from a live call.
final class AIProviderTests: XCTestCase {
    private let defaults = UserDefaults.standard

    override func tearDown() {
        super.tearDown()
        StubURLProtocol.handler = nil
        resetProviderSettings()
        resetConsent()
    }

    // MARK: Catalog / settings

    func testSettingsResolveEachProvidersDefaults() {
        resetProviderSettings()

        XCTAssertEqual(AIProviderSettings.activeProvider, .deepseek, "Existing installs must keep marking")
        // deepseek-flash is a reasoning model that overran an 8K budget with an
        // empty reply on a real paper; chat answers the same prompt directly.
        XCTAssertEqual(AIProviderSettings.resolvedModel, "deepseek-chat")
        XCTAssertEqual(AIProviderSettings.resolvedBaseURL, "https://api.deepseek.com")

        AIProviderSettings.activeProvider = .gemini
        XCTAssertEqual(AIProviderSettings.resolvedModel, "gemini-2.5-flash")
        XCTAssertEqual(
            AIProviderSettings.resolvedBaseURL,
            "https://generativelanguage.googleapis.com/v1beta"
        )
        XCTAssertEqual(
            AIProviderCatalog.models(for: .gemini),
            ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite"]
        )

        AIProviderSettings.setModel("gemini-2.5-pro", for: .gemini)
        XCTAssertEqual(AIProviderSettings.model(for: .gemini), "gemini-2.5-pro")
        AIProviderSettings.setModel("", for: .gemini)
        XCTAssertEqual(AIProviderSettings.model(for: .gemini), "gemini-2.5-flash")

        AIProviderSettings.activeProvider = .custom
        XCTAssertEqual(AIProviderSettings.resolvedModel, "")
        XCTAssertEqual(AIProviderSettings.resolvedBaseURL, "")
        AIProviderSettings.setModel("qwen3", for: .custom)
        AIProviderSettings.setBaseURL("https://gateway.example.com/v1", for: .custom)
        XCTAssertEqual(AIProviderSettings.resolvedModel, "qwen3")
        XCTAssertEqual(AIProviderSettings.resolvedBaseURL, "https://gateway.example.com/v1")
    }

    func testReadinessNeedsAKeyModelAndCustomBase() {
        resetProviderSettings()
        let originalKeys = snapshotKeys()
        defer { restoreKeys(originalKeys) }

        AIProviderSettings.activeProvider = .deepseek
        for provider in AIProviderID.allCases { AIKeyStore.clear(for: provider) }
        XCTAssertFalse(AIProviderSettings.isReadyForMarking)

        try? AIKeyStore.save("sk-test-0123456789abcdef", for: .deepseek)
        XCTAssertTrue(AIProviderSettings.isReadyForMarking)

        // A custom endpoint without a model cannot mark even with a key.
        AIProviderSettings.activeProvider = .custom
        try? AIKeyStore.save("custom-key", for: .custom)
        XCTAssertFalse(AIProviderSettings.isReadyForMarking)
        AIProviderSettings.setModel("qwen3", for: .custom)
        XCTAssertFalse(AIProviderSettings.isReadyForMarking, "No base URL yet")
        AIProviderSettings.setBaseURL("https://gateway.example.com/v1", for: .custom)
        XCTAssertTrue(AIProviderSettings.isReadyForMarking)
    }

    func testBaseURLMustBeHTTPS() {
        XCTAssertTrue(AIProviderSettings.isAcceptableBaseURL("https://api.example.com/v1"))
        XCTAssertFalse(AIProviderSettings.isAcceptableBaseURL("http://api.example.com/v1"))
        XCTAssertFalse(AIProviderSettings.isAcceptableBaseURL("api.example.com"))
        XCTAssertFalse(AIProviderSettings.isAcceptableBaseURL(""))
    }

    // MARK: Keychain

    func testKeysRoundTripPerProviderAndKeepTheDeepSeekItem() throws {
        let originals = snapshotKeys()
        defer { restoreKeys(originals) }

        let deepseek = "sk-test-0123456789abcdef"
        let gemini = "AIza" + String(repeating: "b", count: 28)
        let custom = "custom-endpoint-key"

        for provider in AIProviderID.allCases { AIKeyStore.clear(for: provider) }

        try AIKeyStore.save(deepseek, for: .deepseek)
        try AIKeyStore.save(gemini, for: .gemini)
        try AIKeyStore.save(custom, for: .custom)

        // The existing install reads the old account name unchanged.
        XCTAssertEqual(AIKeyStore.key(for: .deepseek), deepseek)
        XCTAssertEqual(AIKeyStore.key(for: .gemini), gemini)
        XCTAssertEqual(AIKeyStore.key(for: .custom), custom)

        XCTAssertEqual(AIKeyStore.maskedKey(for: .deepseek), "sk-…cdef")
        XCTAssertEqual(AIKeyStore.maskedKey(for: .gemini), "AIza…bbbb")
        XCTAssertEqual(AIKeyStore.maskedKey(for: .custom), "…-key")
        XCTAssertFalse(AIKeyStore.maskedKey(for: .deepseek)?.contains("0123456789ab") == true)

        // Removing one provider's key must not touch another's.
        AIKeyStore.clear(for: .gemini)
        XCTAssertNil(AIKeyStore.key(for: .gemini))
        XCTAssertEqual(AIKeyStore.key(for: .deepseek), deepseek)
        XCTAssertEqual(AIKeyStore.key(for: .custom), custom)
    }

    func testEachProviderRejectsAnotherProvidersKey() {
        let originals = snapshotKeys()
        defer { restoreKeys(originals) }

        let gemini = "AIza" + String(repeating: "c", count: 28)
        let deepseek = "sk-test-0123456789abcdef"

        XCTAssertThrowsError(try AIKeyStore.save(gemini, for: .deepseek), "No sk- prefix")
        XCTAssertThrowsError(try AIKeyStore.save(deepseek, for: .gemini), "A DeepSeek key is too short for Gemini")
        XCTAssertThrowsError(try AIKeyStore.save("", for: .gemini))
        XCTAssertThrowsError(try AIKeyStore.save(String(repeating: "x", count: 12), for: .gemini))

        XCTAssertNoThrow(try AIKeyStore.save(gemini, for: .gemini))
        // A custom endpoint defines its own key shape; only emptiness is wrong.
        XCTAssertNoThrow(try AIKeyStore.save("abc", for: .custom))
        XCTAssertThrowsError(try AIKeyStore.save("   ", for: .custom))
    }

    // MARK: Endpoint joins

    func testOpenAIEndpointJoinAcceptsBaseWithV1AndFullPath() {
        XCTAssertEqual(
            OpenAICompatibleProvider.endpointURL(base: "https://api.deepseek.com", endpoint: "/chat/completions")?.absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleProvider.endpointURL(base: "https://api.deepseek.com/", endpoint: "/chat/completions")?.absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleProvider.endpointURL(base: "https://gateway.example.com/v1", endpoint: "/chat/completions")?.absoluteString,
            "https://gateway.example.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenAICompatibleProvider.endpointURL(base: "https://gateway.example.com/v1/chat/completions", endpoint: "/chat/completions")?.absoluteString,
            "https://gateway.example.com/v1/chat/completions",
            "A base that already names the endpoint is used as-is"
        )
        XCTAssertEqual(
            OpenAICompatibleProvider.endpointURL(base: "https://gateway.example.com/v1", endpoint: "/models")?.absoluteString,
            "https://gateway.example.com/v1/models"
        )
    }

    // MARK: Gemini transport

    func testGeminiRequestShapeAndResponseDecoding() async throws {
        let markingJSON = """
        {"questions":[{"question_ref":"1(a)","page_index":0,"anchor_x":0.5,"anchor_y":0.5,\
        "awarded_mark":2.0,"max_mark":2.0,"feedback":"Correct.","confidence":"high"}],\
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
            provider: .gemini,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            modelName: "gemini-2.5-flash",
            apiKey: "AIza" + String(repeating: "d", count: 28)
        )
        let provider = GeminiMarkingProvider(config: providerConfig, session: Self.stubSession())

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
            studentName: "Ali"
        )

        XCTAssertEqual(output.questions.first?.questionRef, "1(a)")
        XCTAssertEqual(output.questions.first?.awardedMark, 2)
        XCTAssertEqual(output.overallComment, "Solid.")
        XCTAssertEqual(capturedPath, "/v1beta/models/gemini-2.5-flash:generateContent")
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
            provider: .gemini,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            modelName: "gemini-2.5-flash",
            apiKey: "AIza" + String(repeating: "e", count: 28)
        )
        let provider = GeminiMarkingProvider(config: providerConfig, session: Self.stubSession())

        do {
            _ = try await provider.markSubmission(
                studentPages: [],
                layoutMode: "on_worksheet",
                rubric: [],
                profileMarkdown: "",
                feedbackLanguage: "en",
                studentName: "Ali"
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

    // MARK: Consent

    func testLegacyConsentCountsForDeepSeekOnly() {
        resetConsent()
        defaults.set(true, forKey: "aiConsent.v1")

        XCTAssertTrue(AIConsent.isGranted(for: .deepseek), "v1 was a DeepSeek grant")
        XCTAssertFalse(AIConsent.isGranted(for: .gemini))
        XCTAssertFalse(AIConsent.isGranted(for: .custom))

        AIConsent.grant(for: .gemini)
        XCTAssertTrue(AIConsent.isGranted(for: .gemini))
        XCTAssertTrue(AIConsent.isGranted(for: .deepseek), "A Gemini grant is not a DeepSeek grant")

        AIConsent.revoke(for: .deepseek)
        XCTAssertFalse(AIConsent.isGranted(for: .deepseek), "Turning off also clears the legacy grant")
        XCTAssertNil(defaults.object(forKey: "aiConsent.v1"))
    }

    func testActiveConsentFollowsTheActiveProvider() {
        resetConsent()
        let originalProvider = AIProviderSettings.activeProvider
        defer { AIProviderSettings.activeProvider = originalProvider }

        defaults.set(true, forKey: "aiConsent.v1")
        AIProviderSettings.activeProvider = .gemini
        XCTAssertFalse(AIConsent.isGranted, "DeepSeek's v1 grant cannot send pages to Gemini")

        AIConsent.grant()
        XCTAssertTrue(AIConsent.isGranted)
        XCTAssertTrue(defaults.bool(forKey: "aiConsent.v2.gemini"))
    }

    // MARK: Helpers

    private func resetProviderSettings() {
        defaults.removeObject(forKey: "aiProvider.active")
        for provider in AIProviderID.allCases {
            defaults.removeObject(forKey: "aiProvider.model.\(provider.rawValue)")
            defaults.removeObject(forKey: "aiProvider.baseURL.\(provider.rawValue)")
        }
    }

    private func resetConsent() {
        defaults.removeObject(forKey: "aiConsent.v1")
        for provider in AIProviderID.allCases {
            defaults.removeObject(forKey: "aiConsent.v2.\(provider.rawValue)")
        }
    }

    private func snapshotKeys() -> [AIProviderID: String?] {
        Dictionary(uniqueKeysWithValues: AIProviderID.allCases.map { ($0, AIKeyStore.key(for: $0)) })
    }

    private func restoreKeys(_ keys: [AIProviderID: String?]) {
        for provider in AIProviderID.allCases {
            if let key = keys[provider] ?? nil {
                try? AIKeyStore.save(key, for: provider)
            } else {
                AIKeyStore.clear(for: provider)
            }
        }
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

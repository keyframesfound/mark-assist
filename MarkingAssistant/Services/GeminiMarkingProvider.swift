import Foundation

/// Google Gemini's `generateContent` endpoint.
///
/// Gemini speaks a different wire format from the OpenAI-compatible adapter —
/// a system instruction, typed parts, and inline image bytes — but receives the
/// same prompt text and returns the same JSON, so every job behaves alike.
struct GeminiMarkingProvider: AIMarkingProvider {
    let config: AIProviderConfig
    let session: URLSession

    init(config: AIProviderConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    func normaliseScheme(blankPages: [PagePayload], schemePages: [PagePayload]) async throws -> SchemeExtraction {
        let prompt = AIMarkingPrompts.scheme(blankPages: blankPages, schemePages: schemePages)
        let images = blankPages + schemePages
        do {
            let content = try await generate(
                prompt,
                images: images,
                maxTokens: 32768,
                // Same reasoning as the OpenAI adapter: the rubric read is
                // the import's gate, so one honest failure beats four slow ones.
                attempts: 1
            )
            return try AIMarkingJSON.decode(SchemeExtraction.self, from: content)
        } catch ProviderError.badJSON {
            let content = try await generate(prompt, images: images, maxTokens: 32768, attempts: 1)
            return try AIMarkingJSON.decode(SchemeExtraction.self, from: content)
        }
    }

    func markSubmission(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String
    ) async throws -> MarkingOutput {
        let prompt = AIMarkingPrompts.marking(
            studentPages: studentPages,
            layoutMode: layoutMode,
            rubric: rubric,
            profileMarkdown: profileMarkdown,
            feedbackLanguage: feedbackLanguage,
            studentName: studentName
        )
        do {
            let content = try await generate(prompt, images: studentPages, maxTokens: 32768)
            return try AIMarkingJSON.decode(MarkingOutput.self, from: content)
        } catch ProviderError.badJSON {
            let retry = try await generate(prompt, images: studentPages, maxTokens: 32768)
            return try AIMarkingJSON.decode(MarkingOutput.self, from: retry)
        }
    }

    private struct RegionResponse: Decodable {
        struct Box: Decodable {
            let x: Double
            let y: Double
            let w: Double
            let h: Double
        }

        struct Item: Decodable {
            let questionRef: String
            let questionBox: Box
            let answerBox: Box

            enum CodingKeys: String, CodingKey {
                case questionRef = "question_ref"
                case questionBox = "question_box"
                case answerBox = "answer_box"
            }
        }

        let regions: [Item]
    }

    func detectQuestionRegions(
        page: PagePayload,
        pageIndex: Int,
        questionRefs: [String]
    ) async throws -> QuestionRegionSet {
        let prompt = AIMarkingPrompts.regions(
            page: page,
            pageIndex: pageIndex,
            questionRefs: questionRefs
        )

        let content: String
        do {
            content = try await generate(prompt, images: [page], maxTokens: 8192)
        } catch ProviderError.badJSON {
            content = try await generate(prompt, images: [page], maxTokens: 8192)
        }

        let decoded: RegionResponse
        do {
            decoded = try AIMarkingJSON.decode(RegionResponse.self, from: content)
        } catch ProviderError.badJSON {
            // One clean retry: truncation is usually a sampling accident.
            let retry = try await generate(prompt, images: [page], maxTokens: 8192)
            decoded = try AIMarkingJSON.decode(RegionResponse.self, from: retry)
        }

        let wanted = Dictionary(
            questionRefs.map { (QuestionRef.key($0), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let regions = decoded.regions.compactMap { item -> QuestionRegion? in
            guard let ref = wanted[QuestionRef.key(item.questionRef)] else { return nil }
            let questionBox = NormalizedBox(
                x: item.questionBox.x,
                y: item.questionBox.y,
                w: item.questionBox.w,
                h: item.questionBox.h
            )
            let answerBox = NormalizedBox(
                x: item.answerBox.x,
                y: item.answerBox.y,
                w: item.answerBox.w,
                h: item.answerBox.h
            )
            guard questionBox.isPlausible, answerBox.isPlausible else { return nil }
            return QuestionRegion(
                questionRef: ref,
                questionBox: questionBox.clamped(),
                answerBox: answerBox.clamped()
            )
        }
        return QuestionRegionSet(
            version: QuestionRegionSet.currentVersion,
            pageIndex: pageIndex,
            refsSignature: QuestionRegionSet.signature(for: questionRefs),
            regions: regions
        )
    }

    func guidanceFromReferences(text: String, images: [PagePayload]) async throws -> String {
        let prompt = AIMarkingPrompts.guidance(text: text)
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            return try await generate(
                prompt,
                images: images,
                maxTokens: 4096,
                jsonMode: false
            )
        } catch ProviderError.imageRejected {
            // A scan with no text layer has nothing to fall back to — surface
            // the failure instead of writing a generic guide.
            guard !source.isEmpty else { throw ProviderError.imageRejected }
            return try await generate(
                prompt,
                images: [],
                maxTokens: 4096,
                jsonMode: false
            )
        }
    }

    // MARK: Transport

    private func generate(
        _ prompt: AIMarkingPrompts.Prompt,
        images: [PagePayload],
        maxTokens: Int,
        jsonMode: Bool = true,
        attempts: Int = ProviderRetryPolicy.maxAttempts
    ) async throws -> String {
        guard !config.apiKey.isEmpty else { throw ProviderError.missingAPIKey }

        var parts: [[String: Any]] = []
        if !prompt.cachedPrefix.isEmpty {
            parts.append(["text": prompt.cachedPrefix])
        }
        parts.append(["text": prompt.user])
        for page in images {
            parts.append([
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": page.jpegBase64,
                ],
            ])
        }

        var generation: [String: Any] = [
            "maxOutputTokens": maxTokens,
            "temperature": 0.2,
        ]
        // Forcing JSON keeps the marking decode honest; the guidance brief is
        // prose, so its response type stays unset.
        if jsonMode {
            generation["responseMimeType"] = "application/json"
        }

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": prompt.system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generation,
        ]

        var request = URLRequest(url: try endpoint())
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        ImportLog.write("Gemini request: model \(config.modelName), \(images.count) image(s), maxTokens \(maxTokens)")
        let data: Data
        do {
            data = try await send(request, attempts: attempts)
            ImportLog.write("Gemini response in \(Int(Date().timeIntervalSince(started)))s, \(data.count) bytes")
        } catch {
            ImportLog.write("Gemini failed after \(Int(Date().timeIntervalSince(started)))s: \(error)")
            throw error
        }

        struct Response: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable { let text: String? }
                    let parts: [Part]?
                }
                let content: Content?
            }
            let candidates: [Candidate]?
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        let text = response.candidates?
            .first?
            .content?
            .parts?
            .compactMap(\.text)
            .joined() ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.emptyResponse
        }
        return text
    }

    /// `…/models/<model>:generateContent`. The key travels in the
    /// `x-goog-api-key` header rather than `?key=`, so it cannot leak into
    /// URL-shaped diagnostics or a proxy log.
    private func endpoint() throws -> URL {
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty,
              let url = URL(string: "\(base)/models/\(config.modelName):generateContent")
        else { throw ProviderError.badURL }
        return url
    }

    private func send(_ request: URLRequest, attempts: Int) async throws -> Data {
        var attempt = 1
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse }
                if (200..<300).contains(http.statusCode) { return data }
                // Gemini reports "cannot process this image" as 400, but so
                // does a wrong model name or a malformed body. Only the image
                // case is worth retrying without images; the rest must fail
                // with what Google actually said.
                let detail = String(data: data, encoding: .utf8) ?? ""
                if http.statusCode == 400 {
                    let lowered = detail.lowercased()
                    let imageProblem = ["image", "inline_data", "inline data", "mime", "media"]
                        .contains { lowered.contains($0) }
                    if imageProblem { throw ProviderError.imageRejected }
                }
                throw ProviderError.http(
                    status: http.statusCode,
                    detail: String(detail.prefix(300))
                )
            } catch {
                guard shouldRetry(error, attempt: attempt, maxAttempts: attempts) else { throw error }
                let pause = ProviderRetryPolicy.delay(
                    forAttempt: attempt,
                    jitter: Double.random(in: 0...0.35)
                )
                try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                attempt += 1
            }
        }
    }

    private func shouldRetry(_ error: Error, attempt: Int, maxAttempts: Int) -> Bool {
        guard attempt < maxAttempts else { return false }
        guard let provider = error as? ProviderError else {
            return ProviderRetryPolicy.isRetryable(urlError: error)
        }
        if case let .http(status, _) = provider {
            return ProviderRetryPolicy.isRetryable(status: status)
        }
        return false
    }
}

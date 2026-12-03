import Foundation
import ImageIO
import UIKit

/// Marking with Gemini directly or through an OpenAI-compatible gateway.
///
struct GeminiMarkingProvider: AIMarkingProvider {
    let config: AIProviderConfig
    let session: URLSession
    let isConsentGranted: () -> Bool

    init(
        config: AIProviderConfig,
        session: URLSession = .shared,
        isConsentGranted: (() -> Bool)? = nil
    ) {
        self.config = config
        self.session = session
        self.isConsentGranted = isConsentGranted ?? {
            AIConsent.isGranted(for: config.connection, destination: config.destination)
        }
    }

    func normaliseScheme(
        blankPages: [PagePayload],
        schemePages: [PagePayload],
        paperLanguage: PaperLanguage
    ) async throws -> SchemeExtraction {
        let prompt = AIMarkingPrompts.scheme(
            blankPages: blankPages,
            schemePages: schemePages,
            paperLanguage: paperLanguage
        )
        let images = blankPages + schemePages
        return try await generateJSON(
            SchemeExtraction.self, prompt: prompt, images: images, schema: Self.schemeSchema,
            maxTokens: 32768, thinking: gradingThinking, attempts: 1
        )
    }

    func markSubmission(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String,
        paperLanguage: PaperLanguage
    ) async throws -> MarkingOutput {
        let prompt = AIMarkingPrompts.marking(
            studentPages: studentPages,
            layoutMode: layoutMode,
            rubric: rubric,
            profileMarkdown: profileMarkdown,
            feedbackLanguage: feedbackLanguage,
            studentName: studentName,
            paperLanguage: paperLanguage
        )
        let multipleChoiceKeys = MultipleChoiceMarker.key(from: rubric)
        return try await generateJSON(
            MarkingOutput.self, prompt: prompt, images: studentPages, schema: Self.markingSchema,
            maxTokens: 32768, thinking: gradingThinking
        ) { output in
            guard output.questions.allSatisfy({
                multipleChoiceKeys[QuestionRef.key($0.questionRef)] == nil || $0.selectedOption != nil
            }) else {
                throw ProviderError.badJSON(underlying: "Gemini omitted a multiple-choice selection.")
            }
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

        let decoded = try await generateJSON(
            RegionResponse.self, prompt: prompt, images: [page], schema: Self.regionSchema,
            maxTokens: 8192, thinking: "low"
        )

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
                maxTokens: 4096
            )
        } catch ProviderError.imageRejected {
            // A scan with no text layer has nothing to fall back to — surface
            // the failure instead of writing a generic guide.
            guard !source.isEmpty else { throw ProviderError.imageRejected }
            return try await generate(
                prompt,
                images: [],
                maxTokens: 4096
            )
        }
    }

    func verifyConnection() async throws -> String {
        let prompt = AIMarkingPrompts.Prompt(system: "Reply with OK.", cachedPrefix: "", user: "Connection test.")
        _ = try await generate(prompt, images: [], maxTokens: 256, attempts: 1, requiresConsent: false)
        return "Connected to \(config.modelLabel)."
    }

    private var gradingThinking: String {
        config.model == .quality ? "high" : "low"
    }

    private func generateJSON<T: Decodable>(
        _ type: T.Type,
        prompt: AIMarkingPrompts.Prompt,
        images: [PagePayload],
        schema: [String: Any],
        maxTokens: Int,
        thinking: String,
        attempts: Int = ProviderRetryPolicy.maxAttempts,
        validate: (T) throws -> Void = { _ in }
    ) async throws -> T {
        func decode(_ content: String) throws -> T {
            let result = try AIMarkingJSON.decode(type, from: content)
            try validate(result)
            return result
        }
        do {
            let content = try await generate(
                prompt, images: images, maxTokens: maxTokens, schema: schema,
                thinking: thinking, attempts: attempts
            )
            return try decode(content)
        } catch let error as ProviderError {
            let retryTokens: Int
            let retrySchema: [String: Any]?
            switch error {
            case .badJSON:
                retryTokens = maxTokens
                retrySchema = schema
            case .outputTruncated:
                retryTokens = min(maxTokens * 2, 65535)
                retrySchema = schema
            case .structuredOutputUnsupported:
                retryTokens = maxTokens
                retrySchema = nil
            default: throw error
            }
            let content = try await generate(
                prompt, images: images, maxTokens: retryTokens, schema: retrySchema,
                thinking: thinking, attempts: 1
            )
            return try decode(content)
        }
    }

    // MARK: Transport

    private func generate(
        _ prompt: AIMarkingPrompts.Prompt,
        images: [PagePayload],
        maxTokens: Int,
        schema: [String: Any]? = nil,
        thinking: String = "low",
        attempts: Int = ProviderRetryPolicy.maxAttempts,
        requiresConsent: Bool = true
    ) async throws -> String {
        if let error = config.setupError { throw error }
        guard !requiresConsent || isConsentGranted() else { throw ProviderError.consentRequired }

        var request = URLRequest(url: try endpoint())
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch config.connection {
        case .gemini:
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try Self.googleBody(prompt, images: images, maxTokens: maxTokens, schema: schema, thinking: thinking)
        case .custom:
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            request.httpBody = try gatewayBody(prompt, images: images, maxTokens: maxTokens, schema: schema, thinking: thinking)
        }

        let started = Date()
        ImportLog.write("Gemini request: \(images.count) image(s), maxTokens \(maxTokens)")
        let data = try await send(request, attempts: attempts, requiresConsent: requiresConsent)
        ImportLog.write("Gemini response in \(Int(Date().timeIntervalSince(started)))s, \(data.count) bytes")

        switch config.connection {
        case .gemini: return try Self.answer(in: data, model: config.modelID)
        case .custom: return try Self.gatewayAnswer(in: data, model: config.modelID)
        }
    }

    private static func googleBody(
        _ prompt: AIMarkingPrompts.Prompt,
        images: [PagePayload],
        maxTokens: Int,
        schema: [String: Any]?,
        thinking: String
    ) throws -> Data {
        var parts: [[String: Any]] = []
        if !prompt.cachedPrefix.isEmpty {
            parts.append(["text": prompt.cachedPrefix])
        }
        parts.append(["text": prompt.user])
        for (index, page) in images.enumerated() {
            parts.append(["text": "Image \(index + 1) — page index \(page.pageIndex)"])
            parts.append([
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": page.jpegBase64,
                ],
            ])
        }

        var generation: [String: Any] = [
            "maxOutputTokens": maxTokens,
            "thinkingConfig": ["thinkingLevel": thinking],
        ]
        if let schema {
            generation["responseMimeType"] = "application/json"
            generation["responseJsonSchema"] = schema
        }

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": prompt.system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generation,
        ]

        return try JSONSerialization.data(withJSONObject: body)
    }

    private func gatewayBody(
        _ prompt: AIMarkingPrompts.Prompt,
        images: [PagePayload],
        maxTokens: Int,
        schema: [String: Any]?,
        thinking: String
    ) throws -> Data {
        let isSayo = AIProviderSettings.isSayo(config.destination)
        let limit = isSayo ? 4_490_000 : Int.max
        let userText = [prompt.cachedPrefix, prompt.user].filter { !$0.isEmpty }.joined(separator: "\n\n")
        func encode(_ jpegs: [String]) throws -> Data {
            var parts: [[String: Any]] = [["type": "text", "text": userText]]
            for (index, pair) in zip(images, jpegs).enumerated() {
                parts.append(["type": "text", "text": "Image \(index + 1) — page index \(pair.0.pageIndex)"])
                parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(pair.1)"]])
            }
            let messages: [[String: Any]] = [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": images.isEmpty ? userText as Any : parts],
            ]
            var body: [String: Any] = [
                "model": config.modelID, "messages": messages, "max_tokens": maxTokens, "stream": false,
            ]
            if isSayo { body["reasoning"] = ["effort": thinking] }
            if let schema {
                body["response_format"] = [
                    "type": "json_schema", "json_schema": ["name": "marking_response", "schema": schema],
                ]
            }
            return try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        }

        let original = try encode(images.map(\.jpegBase64))
        guard original.count > limit else { return original }
        for (edge, quality) in [(1500, 0.78), (1200, 0.68), (1000, 0.6)] {
            let compressed = images.map { Self.smallerJPEG($0.jpegBase64, longEdge: edge, quality: quality) }
            let body = try encode(compressed)
            if body.count <= limit { return body }
        }
        throw ProviderError.payloadTooLarge
    }

    private static func smallerJPEG(_ base64: String, longEdge: Int, quality: CGFloat) -> String {
        guard let data = Data(base64Encoded: base64),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: longEdge,
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: quality),
              jpeg.count < data.count
        else { return base64 }
        return jpeg.base64EncodedString()
    }

    static func gatewayAnswer(in data: Data, model: String) throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                    let refusal: String?
                }
                let message: Message?
                let finish_reason: String?
            }
            let choices: [Choice]
        }
        guard let response = try? JSONDecoder().decode(Completion.self, from: data) else {
            throw ProviderError.badResponse
        }
        guard let choice = response.choices.first else { throw ProviderError.emptyResponse }
        if choice.finish_reason == "length" { throw ProviderError.outputTruncated(model: model) }
        if choice.finish_reason == "content_filter" || choice.message?.refusal?.isEmpty == false {
            throw ProviderError.safetyBlocked
        }
        guard let content = choice.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty
        else { throw ProviderError.emptyResponse }
        return content
    }

    static func answer(in data: Data, model: String) throws -> String {
        struct Response: Decodable {
            struct PromptFeedback: Decodable { let blockReason: String? }
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable {
                        let text: String?
                        let thought: Bool?
                    }
                    let parts: [Part]?
                }
                let content: Content?
                let finishReason: String?
            }
            let candidates: [Candidate]?
            let promptFeedback: PromptFeedback?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw ProviderError.badResponse
        }
        let candidate = response.candidates?.first
        if candidate?.finishReason == "MAX_TOKENS" { throw ProviderError.outputTruncated(model: model) }
        if let reason = response.promptFeedback?.blockReason, reason != "BLOCK_REASON_UNSPECIFIED" {
            throw ProviderError.safetyBlocked
        }
        if let reason = candidate?.finishReason,
           ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(reason) {
            throw ProviderError.safetyBlocked
        }
        let text = candidate?.content?
            .parts?
            .compactMap { $0.thought == true ? nil : $0.text }
            .joined() ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.emptyResponse
        }
        return text
    }

    private func endpoint() throws -> URL {
        guard let destination = config.destination else { throw ProviderError.badURL }
        if config.connection == .custom { return destination }
        return destination.appendingPathComponent("models").appendingPathComponent("\(config.modelID):generateContent")
    }

    private func send(_ request: URLRequest, attempts: Int, requiresConsent: Bool) async throws -> Data {
        var attempt = 1
        while true {
            guard !requiresConsent || isConsentGranted() else { throw ProviderError.consentRequired }
            do {
                let (data, response) = try await session.data(for: request, delegate: RejectRedirect())
                guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse }
                if (200..<300).contains(http.statusCode) { return data }
                let detail = String(data: data, encoding: .utf8) ?? ""
                let message = detail.lowercased()
                if http.statusCode == 413 { throw ProviderError.payloadTooLarge }
                if config.connection == .custom, [400, 422].contains(http.statusCode),
                   ["response_format", "json_schema"].contains(where: { message.contains($0) }) {
                    throw ProviderError.structuredOutputUnsupported
                }
                if [400, 403].contains(http.statusCode),
                   ["user_location_not_supported", "location is not supported", "region is not supported"]
                      .contains(where: { message.contains($0) }) {
                    throw ProviderError.regionUnavailable
                }
                if http.statusCode == 400, detail.contains("API_KEY_INVALID") {
                    throw ProviderError.http(status: 401, detail: "")
                }
                if Self.isImageRejection(status: http.statusCode, body: detail) {
                    throw ProviderError.imageRejected
                }
                throw ProviderError.http(
                    status: http.statusCode,
                    detail: ""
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

    static func isImageRejection(status: Int, body: String) -> Bool {
        guard status == 400 else { return false }
        let detail = body.lowercased()
        return ["image", "inline_data", "inline data", "mime", "media", "vision", "content type", "multimodal"]
            .contains { detail.contains($0) }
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

private final class RejectRedirect: NSObject, URLSessionTaskDelegate {
    // The selected endpoint is the destination the teacher approved.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private extension GeminiMarkingProvider {
    static func object(_ properties: [String: [String: Any]], optional: Set<String> = []) -> [String: Any] {
        [
            "type": "object",
            "properties": properties,
            "required": properties.keys.filter { !optional.contains($0) }.sorted(),
        ]
    }

    static func array(_ item: [String: Any]) -> [String: Any] {
        ["type": "array", "items": item]
    }

    static var string: [String: Any] { ["type": "string"] }
    static var number: [String: Any] { ["type": "number"] }
    static var integer: [String: Any] { ["type": "integer"] }

    static var schemeSchema: [String: Any] {
        let option = object([
            "id": string,
            "label": string,
            "detail": string,
        ], optional: ["detail"])
        let clarification = object([
            "id": string,
            "question_ref": string,
            "question": string,
            "context": string,
            "options": array(option),
            "recommended_option_id": string,
        ], optional: ["question_ref", "context"])
        return object([
            "questions": array(object([
                "question_ref": string,
                "blank_page_index": integer,
                "anchor_x": number,
                "anchor_y": number,
                "question_text": string,
                "marking_criteria": string,
                "model_answer": string,
                "max_mark": number,
                "question_kind": ["type": "string", "enum": ["auto", "multiple_choice", "short_answer"]],
                "answer_key": string,
            ], optional: ["answer_key", "question_kind"])),
            "clarification_questions": array(clarification),
        ], optional: ["clarification_questions"])
    }

    static var markingSchema: [String: Any] {
        object([
            "questions": array(object([
                "question_ref": string,
                "page_index": integer,
                "anchor_x": number,
                "anchor_y": number,
                "awarded_mark": number,
                "max_mark": number,
                "feedback": string,
                "confidence": ["type": "string", "enum": ["high", "medium", "low"]],
                "selected_option": ["type": "string", "enum": ["", "A", "B", "C", "D", "E"]],
            ])),
            "overall_comment": string,
        ])
    }

    static var regionSchema: [String: Any] {
        let box = object(["x": number, "y": number, "w": number, "h": number])
        return object(["regions": array(object([
            "question_ref": string,
            "question_box": box,
            "answer_box": box,
        ]))])
    }
}

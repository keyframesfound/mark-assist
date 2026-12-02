import Foundation
import Security
import UIKit

// MARK: - DTOs

struct ExtractedQuestion: Codable, Hashable {
    let questionRef: String
    let blankPageIndex: Int
    let anchorX: Double
    let anchorY: Double
    let questionText: String
    let markingCriteria: String
    let modelAnswer: String
    let maxMark: Double

    enum CodingKeys: String, CodingKey {
        case questionRef = "question_ref"
        case blankPageIndex = "blank_page_index"
        case anchorX = "anchor_x"
        case anchorY = "anchor_y"
        case questionText = "question_text"
        case markingCriteria = "marking_criteria"
        case modelAnswer = "model_answer"
        case maxMark = "max_mark"
    }
}

struct SchemeExtraction: Codable {
    let questions: [ExtractedQuestion]
}

struct MarkedQuestion: Codable, Hashable {
    let questionRef: String
    let pageIndex: Int
    let anchorX: Double
    let anchorY: Double
    let awardedMark: Double
    let maxMark: Double
    let feedback: String
    let confidence: String

    enum CodingKeys: String, CodingKey {
        case questionRef = "question_ref"
        case pageIndex = "page_index"
        case anchorX = "anchor_x"
        case anchorY = "anchor_y"
        case awardedMark = "awarded_mark"
        case maxMark = "max_mark"
        case feedback
        case confidence
    }
}

struct MarkingOutput: Codable {
    let questions: [MarkedQuestion]
    let overallComment: String

    enum CodingKeys: String, CodingKey {
        case questions
        case overallComment = "overall_comment"
    }
}

/// What one request needs, resolved from the teacher's provider choice.
struct AIProviderConfig {
    var provider: AIProviderID
    var baseURL: String
    var modelName: String
    var apiKey: String

    static func current() -> AIProviderConfig {
        let provider = AIProviderSettings.activeProvider
        return AIProviderConfig(
            provider: provider,
            baseURL: AIProviderSettings.baseURL(for: provider),
            modelName: AIProviderSettings.model(for: provider),
            apiKey: AIKeyStore.key(for: provider) ?? ""
        )
    }

    var isConfigured: Bool { !apiKey.isEmpty }
}

/// The teacher's own credentials, one Keychain item per provider.
///
/// Keychain, not UserDefaults: a token can spend the account holder's credit,
/// and the app container is readable from a device backup. ThisDeviceOnly
/// keeps it out of iCloud Keychain as well. The account name is
/// "<provider>.apiKey", so the existing `deepseek.apiKey` item keeps working
/// without a migration and switching providers never overwrites another
/// provider's key.
enum AIKeyStore {
    static let service = "hk.edu.ssc.markassist.ai"

    enum StoreError: LocalizedError {
        case empty(AIProviderID)
        case malformed(AIProviderID)
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .empty(let provider):
                "Paste your \(provider.displayName) API key first."
            case .malformed(let provider):
                switch provider {
                case .deepseek:
                    "That does not look like a DeepSeek key — they start with “sk-” and are at least 20 characters."
                case .gemini:
                    "That does not look like a Gemini key — they are at least 30 characters."
                case .custom:
                    "That key is too short for this endpoint."
                }
            case .keychain(let status):
                "The key could not be saved (Keychain error \(status))."
            }
        }
    }

    static func account(for provider: AIProviderID) -> String {
        "\(provider.rawValue).apiKey"
    }

    /// nil when the provider has no key. Read on every request, so replacing
    /// or removing a key takes effect on the next paper, not the next launch.
    static func key(for provider: AIProviderID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: provider),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        return value
    }

    /// The active provider's key — the single surface the marking path and
    /// Settings use when no provider is named.
    static var key: String? { key(for: AIProviderSettings.activeProvider) }

    static var hasKey: Bool { key != nil }

    /// "sk-…9f2a" — enough to recognise which key is installed, not enough to
    /// use it. The sheet never reads the full value back.
    static func maskedKey(for provider: AIProviderID) -> String? {
        guard let key = key(for: provider) else { return nil }
        let prefix = AIProviderCatalog.descriptor(for: provider).keyPrefix
        return prefix + "…" + key.suffix(4)
    }

    static var maskedKey: String? { maskedKey(for: AIProviderSettings.activeProvider) }

    static func save(_ raw: String, for provider: AIProviderID) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        try AIProviderCatalog.validateKey(trimmed, for: provider)

        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: provider),
        ]
        SecItemDelete(base as CFDictionary)

        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    static func save(_ raw: String) throws {
        try save(raw, for: AIProviderSettings.activeProvider)
    }

    static func clear(for provider: AIProviderID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: provider),
        ]
        SecItemDelete(query as CFDictionary)
        // Removing the credential is how the teacher withdraws permission to
        // send papers. Leaving the consent grant behind would let a later key
        // start transmitting again without asking.
        AIConsent.revoke(for: provider)
    }

    static func clear() { clear(for: AIProviderSettings.activeProvider) }
}

/// Confirms a key with the cheapest request each provider offers.
///
/// DeepSeek and custom endpoints list models with GET /models; Gemini's list
/// is public, so the key travels as a query parameter and a 200 proves it is
/// accepted. Neither call spends tokens.
enum AIKeyValidator {
    /// Returns the provider-specific success line shown under the row.
    @discardableResult
    static func verify(
        key: String,
        for provider: AIProviderID,
        baseURL: String,
        model: String
    ) async throws -> String {
        var request: URLRequest
        switch provider {
        case .gemini:
            var components = URLComponents(
                string: "https://generativelanguage.googleapis.com/v1beta/models"
            )
            components?.queryItems = [URLQueryItem(name: "key", value: key)]
            guard let url = components?.url else { throw ProviderError.badURL }
            request = URLRequest(url: url)
        case .deepseek, .custom:
            guard let url = OpenAICompatibleProvider.endpointURL(base: baseURL, endpoint: "/models") else {
                throw ProviderError.badURL
            }
            request = URLRequest(url: url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.http(
                status: http.statusCode,
                detail: String(data: data.prefix(200), encoding: .utf8) ?? ""
            )
        }
        switch provider {
        case .deepseek: return "Connected — DeepSeek accepted this key."
        case .gemini: return "Connected — Google Gemini accepted this key."
        case .custom: return "Connected — the endpoint accepted this key."
        }
    }
}

// MARK: - Provider protocol

protocol AIMarkingProvider {
    /// Job 1: align every question on the blank paper with its criteria.
    func normaliseScheme(
        blankPages: [PagePayload],
        schemePages: [PagePayload]
    ) async throws -> SchemeExtraction

    /// Job 2: mark one student's submission against the confirmed rubric.
    func markSubmission(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String
    ) async throws -> MarkingOutput

    /// Job 3: where each question and its answer space sit on one page.
    /// Vision sees the layout; on-device OCR remains the fallback.
    func detectQuestionRegions(
        page: PagePayload,
        pageIndex: Int,
        questionRefs: [String]
    ) async throws -> QuestionRegionSet

    /// Job 4: distil uploaded past schemes into a reusable Markdown brief.
    func guidanceFromReferences(text: String, images: [PagePayload]) async throws -> String
}

/// A rasterised page plus its OCR text map, ready for the prompt.
struct PagePayload {
    let pageIndex: Int
    let jpegBase64: String
    let ocrFullText: String
    let ocrBlocks: [OCRTextBlock]
    /// A high-accuracy reading of the page, when one could be bought. Empty
    /// for the paper/scheme alignment (print reads fine on-device) and for
    /// installs where the recognition pass is unavailable.
    var transcript: String = ""
}

// MARK: - Payload builders

enum MarkingPayload {
    static func pagePayloads(
        relativeDir: String,
        pageCount: Int?,
        transcripts: [Int: String] = [:]
    ) -> [PagePayload] {
        let directory = FileStorageManager.shared.resolve(relativeDir).deletingLastPathComponent()
        var payloads: [PagePayload] = []
        var index = 0
        while index < 30 {
            let imageURL = directory.appendingPathComponent("page_\(index).jpg")
            let ocrURL = directory.appendingPathComponent("ocr_page_\(index).json")
            guard let data = try? Data(contentsOf: imageURL) else { break }
            let ocr = (try? JSONDecoder().decode(OCRPageResult.self, from: (try? Data(contentsOf: ocrURL)) ?? Data()))
            payloads.append(PagePayload(
                pageIndex: index,
                jpegBase64: data.base64EncodedString(),
                ocrFullText: ocr?.fullText ?? "",
                ocrBlocks: ocr?.blocks ?? [],
                transcript: transcripts[index] ?? ""
            ))
            index += 1
            if let pageCount, index >= pageCount { break }
        }
        return payloads
    }

    /// The page's recognised text, from the page's own cache when it has one.
    ///
    /// DeepSeek reads these pages far better than Vision does — fifteen of
    /// fifteen multiple-choice letters against eleven, and handwriting as
    /// English rather than as "eye sthain" — so the transcript is what the
    /// marking prompt is told the student wrote. It is cached beside the
    /// submission: a re-mark, a teacher edit or a second run of the same class
    /// must not pay for the same page twice.
    ///
    /// One page at a time, and only while a key is configured. A page that
    /// fails to recognise is simply absent from the result, which leaves the
    /// on-device transcript in charge for that page.
    static func transcripts(relativeDir: String) async -> [Int: String] {
        guard DeepSeekOCRService.isAvailable else { return [:] }
        let directory = FileStorageManager.shared.resolve(relativeDir).deletingLastPathComponent()
        var collected: [Int: String] = [:]
        for index in 0..<30 {
            let imageURL = directory.appendingPathComponent("page_\(index).jpg")
            guard let jpeg = try? Data(contentsOf: imageURL) else { break }
            let cacheURL = directory.appendingPathComponent("ocr_text_page_\(index).txt")
            if let cached = try? String(contentsOf: cacheURL, encoding: .utf8),
               !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collected[index] = cached
                continue
            }
            guard let text = await DeepSeekOCRService.shared
                .transcript(forPageJPEG: jpeg, pageIndex: index)
            else { continue }
            collected[index] = text
            try? text.write(to: cacheURL, atomically: true, encoding: .utf8)
        }
        return collected
    }

    /// The transcript block of the marking prompt.
    ///
    /// Pages without a transcript are named and skipped, so the model can tell
    /// "this page said nothing" from "this page was not read".
    static func transcriptSection(for pages: [PagePayload]) -> String {
        let lines = pages.compactMap { page -> String? in
            let text = page.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return "PAGE \(page.pageIndex):\n\(text)"
        }
        guard !lines.isEmpty else { return "(no transcript available — read the page images)" }
        return lines.joined(separator: "\n\n")
    }

    /// Compact OCR coordinate map — every block gets one line.
    ///
    /// Its text is repaired first: the recogniser answers isolated letters with
    /// lookalike punctuation and Cyrillic capitals, and a prompt that says the
    /// student ticked `А` has told the model something false.
    static func ocrMap(for pages: [PagePayload]) -> String {
        pages.map { page in
            let blocks = page.ocrBlocks.prefix(80).map { block in
                let repaired = block.repaired
                return String(format: "[%.2f,%.2f] %@", repaired.x, repaired.y, repaired.text)
            }
            return "PAGE \(page.pageIndex):\n" + blocks.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }
}

// MARK: - Errors

/// One error type for every transport adapter, so the marking queue can
/// classify a failure without knowing which provider produced it.
enum AIProviderError: LocalizedError {
    case badURL
    case badResponse
    case imageRejected
    case http(status: Int, detail: String)
    /// The model spent its whole output budget thinking and returned no answer.
    case outputTruncated(model: String)
    case emptyResponse
    case badJSON(underlying: String)
    case missingAPIKey

    var errorDescription: String? {
        switch self {
        case .badURL: "The AI provider URL is invalid."
        case .badResponse: "The AI provider returned an invalid response."
        case .imageRejected:
            "The selected model does not accept page images. Switch to a vision-capable DeepSeek or Gemini model in Settings → AI Provider, then mark this paper again."
        case .http(let status, let detail):
            switch status {
            case 401, 403:
                "The AI provider rejected the API key (\(status)). Check it in Settings → AI Provider."
            case 402:
                "The provider account has no credit left."
            default:
                "AI provider error \(status): \(detail)"
            }
        case .outputTruncated(let model):
            "The model (\(model)) used its whole reply budget reasoning and returned no marking. Pick a non-reasoning model such as deepseek-chat in Settings → AI Provider."
        case .emptyResponse: "The AI provider returned no content."
        case .badJSON(let underlying): "The AI response was not valid JSON: \(underlying)"
        case .missingAPIKey:
            "No API key is set for the selected AI provider. Add yours in Settings → AI Provider, then start marking again."
        }
    }
}

/// Historical name kept as a typealias so existing call sites can spell the
/// error `ProviderError` without caring which adapter threw it.
typealias ProviderError = AIProviderError

// MARK: - OpenAI-compatible provider

/// Direct URLSession client for any OpenAI-compatible chat endpoint
/// (DeepSeek, OpenRouter, a self-hosted gateway). Sends page images plus the
/// Apple Vision OCR map. A model that cannot read images is a setup problem
/// the teacher has to fix, so it fails loudly instead of retrying text-only.
struct OpenAICompatibleProvider: AIMarkingProvider {
    /// Kept as a member so call sites and tests can keep writing
    /// `OpenAICompatibleProvider.ProviderError` for the shared error type.
    typealias ProviderError = AIProviderError

    let config: AIProviderConfig
    let session: URLSession

    init(config: AIProviderConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    /// Joins a base URL with an API path. A base that already names the
    /// endpoint is used as-is; a trailing slash never doubles. A base ending
    /// in /v1 (the common OpenAI-compatible shape) simply gains the path
    /// after it, so "…/v1" and "…/v1/" both reach "…/v1/chat/completions".
    static func endpointURL(base: String, endpoint: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        let path = endpoint.hasPrefix("/") ? endpoint : "/" + endpoint
        if trimmed.hasSuffix(path) {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + path)
    }

    private struct Message: Codable {
        let role: String
        let content: [ContentPart]
    }

    private struct ContentPart: Codable {
        let type: String
        var text: String?
        var imageURL: ImageURL?

        enum CodingKeys: String, CodingKey {
            case type
            case text
            case imageURL = "image_url"
        }

        struct ImageURL: Codable {
            let url: String
        }
    }

    func normaliseScheme(blankPages: [PagePayload], schemePages: [PagePayload]) async throws -> SchemeExtraction {
        let prompt = AIMarkingPrompts.scheme(blankPages: blankPages, schemePages: schemePages)
        let images = blankPages + schemePages

        // Thinking models occasionally exceed the token budget and truncate
        // the JSON; a fresh request reasons differently, so retry once.
        do {
            let content = try await perform(
                system: prompt.system,
                user: prompt.user,
                images: images,
                maxTokens: 32768,
                // The rubric read is the import's gate. Retrying a dead or
                // slow provider four times made it look stuck for ten
                // minutes; one honest failure is faster to act on, and the
                // pipeline's own deadline still protects the screen.
                attempts: 1
            )
            return try AIMarkingJSON.decode(SchemeExtraction.self, from: content)
        } catch ProviderError.badJSON {
            let content = try await perform(
                system: prompt.system,
                user: prompt.user,
                images: images,
                maxTokens: 32768,
                attempts: 1
            )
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

        let content: String
        do {
            content = try await perform(
                system: prompt.system,
                cachedPrefix: prompt.cachedPrefix,
                user: prompt.user,
                images: studentPages,
                maxTokens: 32768
            )
            return try AIMarkingJSON.decode(MarkingOutput.self, from: content)
        } catch ProviderError.badJSON {
            let retry = try await perform(
                system: prompt.system,
                cachedPrefix: prompt.cachedPrefix,
                user: prompt.user,
                images: studentPages,
                maxTokens: 32768
            )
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

    /// Job 3: where each question and its answer space sit on one page.
    ///
    /// The on-device OCR geometry could only guess the answer area from the
    /// printed question number. A vision model sees the actual layout, so both
    /// marking modes crop and anchor from its boxes first — OCR remains the
    /// fallback when a box is missing or implausible.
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
            content = try await perform(
                system: prompt.system,
                user: prompt.user,
                images: [page],
                maxTokens: 32768
            )
        } catch ProviderError.badJSON {
            content = try await perform(
                system: prompt.system,
                user: prompt.user,
                images: [page],
                maxTokens: 32768
            )
        }

        let decoded: RegionResponse
        do {
            decoded = try AIMarkingJSON.decode(RegionResponse.self, from: content)
        } catch ProviderError.badJSON {
            // One clean retry: truncation is usually a sampling accident.
            let retry = try await perform(
                system: prompt.system,
                user: prompt.user,
                images: [page],
                maxTokens: 32768
            )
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

    /// Job 4: distil uploaded past marking schemes into a reusable Markdown
    /// brief the marker follows alongside the teacher's instructions.
    func guidanceFromReferences(text: String, images: [PagePayload]) async throws -> String {
        let prompt = AIMarkingPrompts.guidance(text: text)
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            return try await perform(
                system: prompt.system,
                cachedPrefix: "",
                user: prompt.user,
                images: images,
                maxTokens: 4096,
                jsonMode: false
            )
        } catch ProviderError.imageRejected {
            // A scan with no text layer has nothing to fall back to — surface
            // the failure instead of writing a generic guide.
            guard !source.isEmpty else { throw ProviderError.imageRejected }
            return try await perform(
                system: prompt.system,
                cachedPrefix: "",
                user: prompt.user,
                images: [],
                maxTokens: 4096,
                jsonMode: false
            )
        }
    }

    // MARK: Chat plumbing

    private func perform(
        system: String,
        cachedPrefix: String = "",
        user: String,
        images: [PagePayload],
        maxTokens: Int,
        jsonMode: Bool = true,
        attempts: Int = ProviderRetryPolicy.maxAttempts
    ) async throws -> String {
        var messages: [Message] = [.init(role: "system", content: [.init(type: "text", text: system)])]
        if !cachedPrefix.isEmpty {
            messages.append(.init(role: "user", content: [.init(type: "text", text: cachedPrefix)]))
        }

        var studentContent: [ContentPart] = [.init(type: "text", text: user, imageURL: nil)]
        for page in images {
            studentContent.append(.init(type: "image_url", text: nil, imageURL: .init(url: "data:image/jpeg;base64,\(page.jpegBase64)")))
        }
        messages.append(.init(role: "user", content: studentContent))

        let messagesBody: [[String: Any]] = messages.map { dict in
            [
                "role": dict.role,
                "content": dict.content.map { part -> [String: Any] in
                    if part.type == "text" {
                        return ["type": "text", "text": part.text ?? ""]
                    }
                    return ["type": "image_url", "image_url": ["url": part.imageURL?.url ?? ""]]
                },
            ] as [String: Any]
        }
        var body: [String: Any] = [
            "model": config.modelName,
            "messages": messagesBody,
            "max_tokens": maxTokens,
            "temperature": 0.2,
        ]
        if jsonMode {
            body["response_format"] = ["type": "json_object"]
        }

        guard let url = Self.endpointURL(base: config.baseURL, endpoint: "/chat/completions") else {
            throw ProviderError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Long enough for a page-heavy read, short enough that a dead
        // connection fails visibly instead of holding the screen for minutes
        // — four attempts at 300s was a twenty-minute spinner.
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Fail here, with a message the teacher can act on, instead of sending
        // an unauthenticated request and turning every paper in the class into
        // a 401.
        guard !config.apiKey.isEmpty else { throw ProviderError.missingAPIKey }
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        ImportLog.write("AI request: provider \(config.provider.rawValue), model \(config.modelName), \(images.count) image(s), maxTokens \(maxTokens)")
        let data: Data
        do {
            data = try await send(
                request,
                attempts: attempts,
                carriesImages: !images.isEmpty
            )
            ImportLog.write("AI response in \(Int(Date().timeIntervalSince(started)))s, \(data.count) bytes")
        } catch {
            ImportLog.write("AI failed after \(Int(Date().timeIntervalSince(started)))s: \(error)")
            throw error
        }

        return try Self.answer(in: data, model: config.modelName)
    }

    /// Pulls the model's answer out of a completion, or says why there isn't one.
    ///
    /// Reasoning models (deepseek-flash among them) put their working in
    /// `reasoning_content` and may return an EMPTY `content` when the output
    /// budget runs out mid-thought. The old decode saw a present-but-empty
    /// string, skipped the nil check, and failed as "unreadable JSON" — a
    /// retry spent the same budget and the paper failed for good. Pure and
    /// internal so the rule is testable without a request.
    static func answer(in data: Data, model: String) throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                    let reasoningContent: String?
                    enum CodingKeys: String, CodingKey {
                        case content
                        case reasoningContent = "reasoning_content"
                    }
                }
                let message: Message
                let finishReason: String?
                enum CodingKeys: String, CodingKey {
                    case message
                    case finishReason = "finish_reason"
                }
            }
            let choices: [Choice]
        }

        let completion = try JSONDecoder().decode(Completion.self, from: data)
        guard let choice = completion.choices.first else { throw ProviderError.emptyResponse }

        let content = (choice.message.content ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !content.isEmpty { return content }

        // A budget that ran out can still leave a complete object in the
        // reasoning; salvage it rather than throwing away a usable answer.
        if let rescued = trailingJSONObject(in: choice.message.reasoningContent) {
            return rescued
        }
        if choice.finishReason == "length" {
            throw ProviderError.outputTruncated(model: model)
        }
        throw ProviderError.emptyResponse
    }

    /// The last complete `{...}` in a block of text, if it is well-formed JSON.
    ///
    /// The object is cut at its matching brace, not at the end of the string:
    /// reasoning usually carries on after the JSON ("Done."), and a tail that
    /// includes that prose is not parseable.
    static func trailingJSONObject(in text: String?) -> String? {
        guard let text else { return nil }
        var starts: [String.Index] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor] == "{" { starts.append(cursor) }
            cursor = text.index(after: cursor)
        }
        // Nested objects parse on their own too (`{"x":0.15,"y":0.07,…}`), so
        // the answer is the LARGEST valid object, not the first or last one.
        var best: String?
        for start in starts {
            guard let end = matchingBrace(in: text, from: start) else { continue }
            let slice = String(text[start...end])
            guard let data = slice.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] != nil
            else { continue }
            if slice.count > (best?.count ?? 0) { best = slice }
        }
        return best
    }

    /// The closing brace that balances the one at `start`, ignoring braces
    /// inside JSON strings.
    private static func matchingBrace(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var cursor = start
        while cursor < text.endIndex {
            let character = text[cursor]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    /// True when a 400 body names an image or vision problem.
    ///
    /// Providers report a model that cannot read images as 400 — but so do a
    /// wrong model name and a malformed body. Only the image case is a vision
    /// rejection; the rest must fail with what the provider actually said.
    /// Pure and internal so the rule is testable without a request.
    static func isVisionRejection(status: Int, body: String) -> Bool {
        guard status == 400 else { return false }
        let lowered = body.lowercased()
        return ["image", "vision", "media", "content type", "multimodal"]
            .contains { lowered.contains($0) }
    }

    /// POSTs the request, waiting out the errors that are worth waiting out.
    ///
    /// Without this, a burst of papers that trips a rate limit marks every one
    /// of them failed permanently. Image-heavy requests also time out on a
    /// slow link, which is equally temporary.
    private func send(
        _ request: URLRequest,
        attempts: Int,
        carriesImages: Bool
    ) async throws -> Data {
        var attempt = 1
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse }
                if (200..<300).contains(http.statusCode) { return data }
                // A rejection of the page images must reach the teacher: a
                // silent retry without them grades handwriting from the OCR
                // text alone and the marks quietly collapse.
                let body = String(data: data, encoding: .utf8) ?? ""
                if carriesImages, Self.isVisionRejection(status: http.statusCode, body: body) {
                    throw ProviderError.imageRejected
                }
                throw ProviderError.http(status: http.statusCode, detail: String(body.prefix(300)))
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

// MARK: - Mock provider (offline demo + tests)

/// Deterministic offline provider: parses question lines out of the OCR text
/// and fabricates plausible marks. Lets the full pipeline run without network.
struct MockMarkingProvider: AIMarkingProvider {
    func normaliseScheme(blankPages: [PagePayload], schemePages: [PagePayload]) async throws -> SchemeExtraction {
        let text = blankPages.map(\.ocrFullText).joined(separator: "\n")
        // Refs must start a printed line — "A 4.0 kg block…" must not yield a
        // phantom question "4". Lettered subs "1(a)", numbered "2.", bare "4".
        let regex = try NSRegularExpression(
            pattern: "^(\\d\\([a-z]\\)|\\d\\.|\\d(?!\\.?\\d))\\s+(.{10,400}?)\\s*\\((\\d+) marks?\\)",
            options: [.dotMatchesLineSeparators, .anchorsMatchLines]
        )
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)

        var questions: [ExtractedQuestion] = []
        var pageIndex = 0
        var yCursor = 0.12
        for (index, match) in matches.prefix(12).enumerated() {
            let ref = String(text[Range(match.range(at: 1), in: text)!])
            let body = String(text[Range(match.range(at: 2), in: text)!])
            let marks = Double(text[Range(match.range(at: 3), in: text)!]) ?? 2
            if index == 4 { pageIndex = 1; yCursor = 0.15 }
            questions.append(ExtractedQuestion(
                questionRef: ref,
                blankPageIndex: pageIndex,
                anchorX: 0.26,
                anchorY: yCursor,
                questionText: body,
                markingCriteria: "1M for correct method, 1A for correct value with unit.",
                modelAnswer: "",
                maxMark: marks
            ))
            yCursor += 0.115
        }
        if questions.isEmpty {
            questions = [
                ExtractedQuestion(questionRef: "1(a)", blankPageIndex: 0, anchorX: 0.26, anchorY: 0.12,
                                  questionText: "Sample question", markingCriteria: "1M, 1A", modelAnswer: "", maxMark: 2),
            ]
        }
        return SchemeExtraction(questions: questions)
    }

    func markSubmission(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String
    ) async throws -> MarkingOutput {
        // Simulated latency keeps the queue's progress, pause and resume
        // observable in tests and demos. It is staggered per student on
        // purpose: three identical sleeps finish together and the banner jumps
        // straight from 0 of 3 to done, so partial progress is never visible.
        let seed = abs(studentName.unicodeScalars.reduce(0) { $0 &+ Int($1.value) })
        try? await Task.sleep(nanoseconds: UInt64(2 + seed % 3) * 1_000_000_000)
        var results: [MarkedQuestion] = []
        for (index, spec) in rubric.enumerated() {
            let roll = (seed + index * 7) % 3
            let ratio: Double = roll == 0 ? 1.0 : (roll == 1 ? 0.5 : 0.0)
            let awarded = (spec.maxMark * ratio).rounded(toNearest: 0.5)
            let feedback: String
            switch roll {
            case 0: feedback = "Correct method and answer; full marks."
            case 1: feedback = "Method mark awarded; arithmetic slip in the final line."
            default: feedback = "Answer missing — no working shown."
            }
            let confidence = roll == 0 ? "high" : (roll == 1 ? "medium" : "low")
            results.append(MarkedQuestion(
                questionRef: spec.questionRef,
                pageIndex: spec.blankPageIndex,
                anchorX: spec.anchorX,
                anchorY: spec.anchorY,
                awardedMark: awarded,
                maxMark: spec.maxMark,
                feedback: feedback,
                confidence: confidence
            ))
        }
        return MarkingOutput(
            questions: results,
            overallComment: "Solid overall; check the arithmetic in multi-step calculations."
        )
    }

    /// Deterministic stand-in for the vision pass: evenly spaced boxes so the
    /// region plumbing (cropping, anchoring, caching) runs offline too.
    func detectQuestionRegions(
        page: PagePayload,
        pageIndex: Int,
        questionRefs: [String]
    ) async throws -> QuestionRegionSet {
        let regions = questionRefs.enumerated().map { index, ref in
            let y = 0.08 + Double(index % 6) * 0.14
            return QuestionRegion(
                questionRef: ref,
                questionBox: NormalizedBox(x: 0.06, y: y, w: 0.88, h: 0.05),
                answerBox: NormalizedBox(x: 0.10, y: y + 0.06, w: 0.60, h: 0.07)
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
        """
        # Marking conventions (offline sample)

        - Award the method mark for a correct approach even when the final value is wrong.
        - Award the answer mark only for the correct value with its unit.
        - Accept equivalent wording and alternative correct methods.
        - Deduct once for a premature rounding error carried through a question.
        """
    }
}

extension Double {
    func rounded(toNearest step: Double) -> Double {
        (self / step).rounded() * step
    }
}

// MARK: - Provider selection

enum MarkingProviderFactory {
    /// The offline provider needs no credential; the real one does.
    static var usesMockProvider: Bool {
        DemoMode.isActive || ProcessInfo.processInfo.arguments.contains("-mockMarking")
    }

    static func make() -> AIMarkingProvider {
        if usesMockProvider {
            return MockMarkingProvider()
        }
        let config = AIProviderConfig.current()
        switch config.provider {
        case .gemini:
            return GeminiMarkingProvider(config: config)
        case .deepseek, .custom:
            return OpenAICompatibleProvider(config: config)
        }
    }
}

/// Text the teacher reads at marking speed.
enum MarkingFeedback {
    /// A short answer, cut down only if it becomes a wall of text.
    ///
    /// The prompt asks for brevity; this is the guard for when a model ignores
    /// it. The limit is deliberately generous — a sentence that needs 200
    /// characters keeps them — but a paragraph still cannot fill the panel.
    static func compact(_ raw: String, limit: Int = 240) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        let head = String(collapsed.prefix(limit))
        if let stop = head.lastIndex(of: "."),
           head.distance(from: head.startIndex, to: stop) > 40 {
            return String(head[...stop])
        }
        return head.trimmingCharacters(in: .whitespaces) + "…"
    }
}

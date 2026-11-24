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

/// The AI service the app marks with.
///
/// No credential ships in the binary. Each teacher connects their own key and
/// it lives in the iPad's Keychain — a bearer token that can spend money does
/// not belong in source, in a plist, or in a build artifact.
enum SchoolAIProvider {
    static let baseURL = "https://api.deepseek.com"
    static let modelName = "deepseek-flash"
    /// Where a teacher creates a key.
    static let keySignupURL = URL(string: "https://platform.deepseek.com/api_keys")!
}

struct AIProviderConfig {
    var baseURL: String
    var modelName: String
    var apiKey: String

    static func current() -> AIProviderConfig {
        AIProviderConfig(
            baseURL: SchoolAIProvider.baseURL,
            modelName: SchoolAIProvider.modelName,
            apiKey: AIKeyStore.key ?? ""
        )
    }

    var isConfigured: Bool { !apiKey.isEmpty }
}

/// The teacher's own DeepSeek credential.
///
/// Keychain, not UserDefaults: this token can spend the account holder's
/// credit, and the app container is readable from a device backup.
/// ThisDeviceOnly keeps it out of iCloud Keychain as well.
enum AIKeyStore {
    private static let service = "com.markassist.MarkingAssistant.ai"
    private static let account = "deepseek.apiKey"

    enum StoreError: LocalizedError {
        case empty
        case malformed
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .empty:
                "Paste your DeepSeek API key first."
            case .malformed:
                "That does not look like a DeepSeek key — they start with “sk-”."
            case .keychain(let status):
                "The key could not be saved (Keychain error \(status))."
            }
        }
    }

    /// nil when no key has been added. Read on every request, so replacing or
    /// removing a key takes effect on the next paper, not the next launch.
    static var key: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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

    static var hasKey: Bool { key != nil }

    /// "sk-…9f2a" — enough to recognise which key is installed, not enough to
    /// use it. The sheet never reads the full value back.
    static var maskedKey: String? {
        guard let key else { return nil }
        return "sk-…" + key.suffix(4)
    }

    static func save(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.empty }
        guard trimmed.hasPrefix("sk-"), trimmed.count >= 20 else { throw StoreError.malformed }

        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)

        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Confirms a key with the cheapest request the provider offers: GET /models
/// lists models and costs no tokens.
enum AIKeyValidator {
    static func verify(_ key: String) async throws {
        guard let url = URL(string: SchoolAIProvider.baseURL + "/models") else {
            throw OpenAICompatibleProvider.ProviderError.badURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenAICompatibleProvider.ProviderError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenAICompatibleProvider.ProviderError.http(
                status: http.statusCode,
                detail: String(data: data.prefix(200), encoding: .utf8) ?? ""
            )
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
}

/// A rasterised page plus its OCR text map, ready for the prompt.
struct PagePayload {
    let pageIndex: Int
    let jpegBase64: String
    let ocrFullText: String
    let ocrBlocks: [OCRTextBlock]
}

// MARK: - Payload builders

enum MarkingPayload {
    static func pagePayloads(relativeDir: String, pageCount: Int?) -> [PagePayload] {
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
                ocrBlocks: ocr?.blocks ?? []
            ))
            index += 1
            if let pageCount, index >= pageCount { break }
        }
        return payloads
    }

    /// Compact OCR coordinate map — every block gets one line.
    static func ocrMap(for pages: [PagePayload]) -> String {
        pages.map { page in
            let blocks = page.ocrBlocks.prefix(80).map { block in
                String(format: "[%.2f,%.2f] %@", block.x, block.y, block.text)
            }
            return "PAGE \(page.pageIndex):\n" + blocks.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }
}

// MARK: - OpenAI-compatible provider

/// Direct URLSession client for any OpenAI-compatible chat endpoint
/// (DeepSeek, OpenRouter, …). Sends page images plus the Apple Vision OCR map;
/// retries text-only if the model rejects image blocks.
struct OpenAICompatibleProvider: AIMarkingProvider {
    let config: AIProviderConfig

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
        let system = """
        You align a question paper with its marking scheme. Return STRICT JSON only, no prose, \
        matching this schema: {"questions":[{"question_ref":"1(a)","blank_page_index":0,\
        "anchor_x":0.78,"anchor_y":0.32,"question_text":"…","marking_criteria":"1M for …, 1A for …",\
        "model_answer":"…","max_mark":2.0}]}. anchor_x/anchor_y are normalized 0–1 coordinates \
        (top-left origin) of the question's answer area on the blank paper. Extract EVERY question. \
        Split total marks per question from "(N marks)" text or the scheme.
        """
        let user = """
        BLANK QUESTION PAPER (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: blankPages))

        MARKING SCHEME (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: schemePages))

        Extract all questions with their criteria, model answers, marks, and anchors.
        """

        // Thinking models occasionally exceed the token budget and truncate
        // the JSON; a fresh request reasons differently, so retry once.
        do {
            let content = try await chat(
                system: system,
                user: user,
                images: blankPages + schemePages,
                maxTokens: 32768,
                // The rubric read is the import's gate. Retrying a dead or
                // slow provider four times made it look stuck for ten
                // minutes; one honest failure is faster to act on, and the
                // pipeline's own deadline still protects the screen.
                attempts: 1
            )
            return try decode(SchemeExtraction.self, from: content)
        } catch ProviderError.badJSON {
            let content = try await chat(
                system: system,
                user: user,
                images: blankPages + schemePages,
                maxTokens: 32768,
                attempts: 1
            )
            return try decode(SchemeExtraction.self, from: content)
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
        let system = """
        You are a fair examiner's assistant marking handwritten student work. Mark ONLY against the \
        given rubric. Award method marks for correct approaches and answer marks for correct values \
        with units. Never exceed max_mark. Return STRICT JSON only matching: \
        {"questions":[{"question_ref":"1(a)","page_index":0,"anchor_x":0.78,"anchor_y":0.32,\
        "awarded_mark":1.0,"max_mark":2.0,"feedback":"…","confidence":"high|medium|low"}],\
        "overall_comment":"…"}. page_index: the 0-based index of the attached student page image \
        where the student's answer for that question appears. anchor_x/anchor_y: normalized \
        top-left-origin coordinates pointing at the student's handwritten answer for that \
        question — never on the printed question text; if the student wrote nothing, anchor \
        just below the question's answer space. "feedback": the reasons the mark was \
        awarded or lost, written as briefly as the point allows — usually one sentence, \
        never a paragraph, never a restatement of the question, no markdown, no line \
        breaks, no lists. The teacher reads it in a narrow panel while marking, so short \
        is kind. Feedback language: \(feedbackLanguage).
        """

        let rubricJSON = (try? JSONEncoder().encode(rubric)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let cachedPrefix = """
        MARKING PROFILE (teacher instructions):
        \(profileMarkdown.isEmpty ? "(none provided — mark strictly by the rubric)" : profileMarkdown)

        CONFIRMED RUBRIC:
        \(rubricJSON)
        """

        let studentPayload = """
        STUDENT: \(studentName)
        LAYOUT MODE: \(layoutMode) — \(layoutMode == "on_worksheet" ? "students wrote answers on the worksheet itself" : "students used separate answer sheets").
        STUDENT PAGE OCR COORDINATE MAP:
        \(MarkingPayload.ocrMap(for: studentPages))

        Mark every rubric question against the student's work.
        """

        let content: String
        do {
            content = try await chat(
                system: system,
                cachedPrefix: cachedPrefix,
                user: studentPayload,
                images: studentPages,
                maxTokens: 32768
            )
            return try decode(MarkingOutput.self, from: content)
        } catch ProviderError.badJSON {
            let retry = try await chat(
                system: system,
                cachedPrefix: cachedPrefix,
                user: studentPayload,
                images: studentPages,
                maxTokens: 32768
            )
            return try decode(MarkingOutput.self, from: retry)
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

    /// Job 4: where each question and its answer space sit on one page.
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
        let system = """
        You locate questions and answer spaces on one scanned worksheet page. You are precise \
        about page geometry. Return STRICT JSON only, with no prose.
        """
        let user = """
        PAGE INDEX: \(pageIndex)
        QUESTION REFERENCES ON THIS PAGE: \(questionRefs.joined(separator: ", "))

        For every reference that is actually printed on this page, return:
        - question_box: the printed question number and its text, tightly bounded.
        - answer_box: the area where the student's handwritten answer for that question is, \
        or where it would be if blank. Include the working and the final answer, but never the \
        printed question text or a neighbouring question's answer.

        Boxes are normalized 0–1 with a top-left origin: \
        {"x":0.08,"y":0.12,"w":0.84,"h":0.05}. Coordinates must describe this page image \
        exactly. Omit references that are not on this page, and never invent a box for a \
        question you cannot see.

        Return exactly:
        {"regions":[{"question_ref":"1(a)","question_box":{"x":0.08,"y":0.12,"w":0.84,"h":0.05},\
        "answer_box":{"x":0.10,"y":0.18,"w":0.60,"h":0.06}}]}

        OCR COORDINATE MAP (may be incomplete):
        \(MarkingPayload.ocrMap(for: [page]))
        """

        let content: String
        do {
            content = try await chat(system: system, user: user, images: [page], maxTokens: 8192)
        } catch ProviderError.badJSON {
            content = try await chat(system: system, user: user, images: [page], maxTokens: 8192)
        }

        let decoded: RegionResponse
        do {
            decoded = try decode(RegionResponse.self, from: content)
        } catch ProviderError.badJSON {
            // One clean retry: truncation is usually a sampling accident.
            let retry = try await chat(system: system, user: user, images: [page], maxTokens: 8192)
            decoded = try decode(RegionResponse.self, from: retry)
        }

        let wanted = Set(questionRefs)
        let regions = decoded.regions.compactMap { item -> QuestionRegion? in
            guard wanted.contains(item.questionRef) else { return nil }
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
                questionRef: item.questionRef,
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

    /// Job 3: distil uploaded past marking schemes into a reusable Markdown
    /// brief the marker follows alongside the teacher's instructions.
    func guidanceFromReferences(text: String, images: [PagePayload]) async throws -> String {
        let system = """
        You are an experienced examiner writing a private marking brief for another examiner. \
        Read the past marking schemes and produce a compact, reusable guide the marker must \
        follow: how method and answer marks are allocated, acceptable alternative answers, \
        ECF/penalty conventions, what earns partial credit, common wrong answers and how they \
        score, and the annotation style used. Be concrete and rule-based, not generic advice. \
        Return Markdown only — short headings and bullets, no preamble, no closing remarks.
        """
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = """
        PAST MARKING SCHEMES / EXAMINER MATERIAL:
        \(source.isEmpty ? "(no text layer — read the attached page images)" : source)

        Write the marking brief now.
        """
        do {
            return try await perform(
                system: system,
                cachedPrefix: "",
                user: user,
                images: images,
                maxTokens: 4096,
                jsonMode: false
            )
        } catch ProviderError.imageRejected {
            // A scan with no text layer has nothing to fall back to — surface
            // the failure instead of writing a generic guide.
            guard !source.isEmpty else { throw ProviderError.imageRejected }
            return try await perform(
                system: system,
                cachedPrefix: "",
                user: user,
                images: [],
                maxTokens: 4096,
                jsonMode: false
            )
        }
    }

    // MARK: Chat plumbing

    private func chat(
        system: String,
        cachedPrefix: String = "",
        user: String,
        images: [PagePayload],
        maxTokens: Int,
        attempts: Int = ProviderRetryPolicy.maxAttempts
    ) async throws -> String {
        do {
            return try await perform(
                system: system,
                cachedPrefix: cachedPrefix,
                user: user,
                images: images,
                maxTokens: maxTokens,
                attempts: attempts
            )
        } catch ProviderError.imageRejected {
            // Text-only retry: same payload without images (plan §5.2).
            return try await perform(
                system: system,
                cachedPrefix: cachedPrefix,
                user: user,
                images: [],
                maxTokens: maxTokens,
                attempts: attempts
            )
        }
    }

    private func perform(
        system: String,
        cachedPrefix: String,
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

        guard let url = URL(string: config.baseURL + "/chat/completions") else {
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
        ImportLog.write("AI request: \(config.modelName), \(images.count) image(s), maxTokens \(maxTokens)")
        let data: Data
        do {
            data = try await send(request, attempts: attempts)
            ImportLog.write("AI response in \(Int(Date().timeIntervalSince(started)))s, \(data.count) bytes")
        } catch {
            ImportLog.write("AI failed after \(Int(Date().timeIntervalSince(started)))s: \(error)")
            throw error
        }

        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        let completion = try JSONDecoder().decode(Completion.self, from: data)
        guard let content = completion.choices.first?.message.content else {
            throw ProviderError.emptyResponse
        }
        return content
    }

    /// POSTs the request, waiting out the errors that are worth waiting out.
    ///
    /// Without this, a burst of papers that trips a rate limit marks every one
    /// of them failed permanently. Image-heavy requests also time out on a
    /// slow link, which is equally temporary.
    private func send(_ request: URLRequest, attempts: Int) async throws -> Data {
        var attempt = 1
        while true {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse }
                if (200..<300).contains(http.statusCode) { return data }
                if http.statusCode == 400 { throw ProviderError.imageRejected }
                let detail = String(data: data, encoding: .utf8)?.prefix(300) ?? ""
                throw ProviderError.http(status: http.statusCode, detail: String(detail))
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

    private func decode<T: Decodable>(_ type: T.Type, from content: String) throws -> T {
        var cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8) else { throw ProviderError.emptyResponse }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.badJSON(underlying: error.localizedDescription)
        }
    }

    enum ProviderError: LocalizedError {
        case badURL
        case badResponse
        case imageRejected
        case http(status: Int, detail: String)
        case emptyResponse
        case badJSON(underlying: String)
        case missingAPIKey

        var errorDescription: String? {
            switch self {
            case .badURL: "The AI provider URL is invalid."
            case .badResponse: "The AI provider returned an invalid response."
            case .imageRejected: "The model rejected image input."
            case .http(let status, let detail):
                switch status {
                case 401, 403:
                    "DeepSeek rejected the API key (\(status)). Check it in Settings → AI Provider."
                case 402:
                    "The DeepSeek account has no credit left (\(status))."
                default:
                    "AI provider error \(status): \(detail)"
                }
            case .emptyResponse: "The AI provider returned no content."
            case .badJSON(let underlying): "The AI response was not valid JSON: \(underlying)"
            case .missingAPIKey:
                "No DeepSeek API key is set. Add yours in Settings → AI Provider, then start marking again."
            }
        }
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
        return OpenAICompatibleProvider(config: .current())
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

import Foundation
import Security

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

    /// `QuestionKind.rawValue`, from the extractor. Absent in every rubric
    /// written before it existed, which decodes to `auto` — the old rule.
    var questionKindRaw: String? = nil
    /// The scheme's key letter for a multiple-choice row, when it names one.
    var answerKey: String? = nil

    enum CodingKeys: String, CodingKey {
        case questionRef = "question_ref"
        case blankPageIndex = "blank_page_index"
        case anchorX = "anchor_x"
        case anchorY = "anchor_y"
        case questionText = "question_text"
        case markingCriteria = "marking_criteria"
        case modelAnswer = "model_answer"
        case maxMark = "max_mark"
        case questionKindRaw = "question_kind"
        case answerKey = "answer_key"
    }

    var questionKind: QuestionKind {
        QuestionKind(rawValue: questionKindRaw ?? "") ?? .auto
    }
}

struct SchemeExtraction: Codable {
    let questions: [ExtractedQuestion]
    var clarificationQuestions: [SchemeQuestion]? = nil

    enum CodingKeys: String, CodingKey {
        case questions
        case clarificationQuestions = "clarification_questions"
    }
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
    var selectedOption: String? = nil

    enum CodingKeys: String, CodingKey {
        case questionRef = "question_ref"
        case pageIndex = "page_index"
        case anchorX = "anchor_x"
        case anchorY = "anchor_y"
        case awardedMark = "awarded_mark"
        case maxMark = "max_mark"
        case feedback
        case confidence
        case selectedOption = "selected_option"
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

/// A marking run captures one route and model so Settings edits cannot redirect it.
struct AIProviderConfig {
    let model: AIProviderSettings.Model
    var apiKey: String
    var connection: AIProviderSettings.Connection = .gemini
    var destination: URL? = AIProviderSettings.googleBaseURL
    var gatewayModelID: String? = nil

    static func current(
        for connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        withKey key: String? = nil
    ) -> AIProviderConfig {
        let destination = AIProviderSettings.destination(for: connection)
        let model = AIProviderSettings.model(for: connection)
        return AIProviderConfig(
            model: model,
            apiKey: key ?? AIKeyStore.key(for: connection, destination: destination) ?? "",
            connection: connection,
            destination: destination,
            gatewayModelID: AIProviderSettings.modelID(for: connection, model: model, destination: destination)
        )
    }

    var modelID: String { gatewayModelID ?? model.rawValue }
    var modelLabel: String {
        if connection == .custom, !AIProviderSettings.isSayo(destination) { return modelID }
        return model.label(for: connection, destination: destination)
    }
    var setupError: ProviderError? {
        if destination == nil { return .badURL }
        if !AIProviderSettings.isGeminiModelID(modelID) { return .invalidModel }
        if apiKey.isEmpty { return .missingAPIKey }
        return nil
    }

    var isConfigured: Bool { setupError == nil }
}

enum AIKeyStore {
    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "hk.edu.ssc.markassist.ai",
            kSecAttrAccount as String: account,
        ]
    }

    private static func account(for connection: AIProviderSettings.Connection, destination: URL?) -> String? {
        guard let destination else { return nil }
        return connection == .gemini ? "gemini.apiKey" : "custom.apiKey.\(destination.absoluteString)"
    }

    enum StoreError: LocalizedError {
        case empty
        case malformed
        case invalidEndpoint
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .empty: "Paste your API key first."
            case .malformed: "Direct Google Gemini API keys are at least 30 characters."
            case .invalidEndpoint: "Enter a valid HTTPS gateway address in Settings."
            case .keychain(let status): "The key could not be saved (Keychain error \(status))."
            }
        }
    }

    private static func read(account: String) -> String? {
        var lookup = query(account: account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        return value
    }

    static func key(for connection: AIProviderSettings.Connection, destination: URL?) -> String? {
        account(for: connection, destination: destination).flatMap(read)
    }

    static var key: String? {
        let connection = AIProviderSettings.connection
        return key(for: connection, destination: AIProviderSettings.destination(for: connection))
    }

    static var maskedKey: String? {
        key.map {
            guard $0.count > 8 else { return "••••" }
            return ($0.hasPrefix("AIza") ? "AIza…" : "…") + $0.suffix(4)
        }
    }

    static func save(
        _ raw: String,
        for connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        destination: URL? = nil
    ) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.empty }
        guard connection == .custom || trimmed.count >= 30 else { throw StoreError.malformed }

        let destination = destination ?? AIProviderSettings.destination(for: connection)
        guard let account = account(for: connection, destination: destination) else { throw StoreError.invalidEndpoint }
        let credential = Data(trimmed.utf8)
        let query = query(account: account)
        let update = [kSecValueData as String: credential]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var record = query
            record[kSecValueData as String] = credential
            record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    static func clear(
        for connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        destination: URL? = nil
    ) {
        let destination = destination ?? AIProviderSettings.destination(for: connection)
        if let account = account(for: connection, destination: destination) {
            SecItemDelete(query(account: account) as CFDictionary)
        }
        AIConsent.revoke(for: connection, destination: destination)
    }
}

// MARK: - Provider protocol

protocol AIMarkingProvider {
    /// Job 1: align every question on the blank paper with its criteria.
    ///
    /// `paperLanguage` is the paper's own language, not the feedback
    /// language: the extractor has to read 分 marks, keep 得分點 criteria
    /// verbatim, and know which script the handwriting will be in.
    func normaliseScheme(
        blankPages: [PagePayload],
        schemePages: [PagePayload],
        paperLanguage: PaperLanguage
    ) async throws -> SchemeExtraction

    /// Job 2: mark one student's submission against the confirmed rubric.
    func markSubmission(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String,
        paperLanguage: PaperLanguage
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
}

// MARK: - Payload builders
enum MarkingPayload {
    static func pagePayloads(relativeDir: String, pageCount: Int?) -> [PagePayload] {
        let directory = FileStorageManager.shared.resolve(relativeDir).deletingLastPathComponent()
        var payloads: [PagePayload] = []
        let limit = min(pageCount ?? 30, 30)
        guard limit > 0 else { return [] }
        for index in 0..<limit {
            let imageURL = directory.appendingPathComponent("page_\(index).jpg")
            let ocrURL = directory.appendingPathComponent("ocr_page_\(index).json")
            guard let data = try? Data(contentsOf: imageURL) else { break }
            let ocr = (try? Data(contentsOf: ocrURL)).flatMap {
                try? JSONDecoder().decode(OCRPageResult.self, from: $0)
            }
            payloads.append(PagePayload(
                pageIndex: index,
                jpegBase64: data.base64EncodedString(),
                ocrFullText: ocr?.fullText ?? "",
                ocrBlocks: ocr?.blocks ?? []
            ))
        }
        return payloads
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
    case invalidModel
    case badResponse
    case imageRejected
    case safetyBlocked
    case regionUnavailable
    case payloadTooLarge
    case structuredOutputUnsupported
    case http(status: Int, detail: String)
    /// The model spent its whole output budget thinking and returned no answer.
    case outputTruncated(model: String)
    case emptyResponse
    case badJSON(underlying: String)
    case missingAPIKey
    case consentRequired

    var errorDescription: String? {
        switch self {
        case .badURL: "Enter a valid HTTPS endpoint in Settings → AI Provider."
        case .invalidModel: "Enter your gateway’s Gemini model ID in Settings → AI Provider."
        case .badResponse: "The AI provider returned an invalid response."
        case .imageRejected:
            "Gemini could not read a page image. Try importing a fresh PDF, then mark the paper again."
        case .safetyBlocked: "Gemini blocked this response. You can review and mark the paper by hand."
        case .regionUnavailable: "Google does not offer this Gemini endpoint in your region."
        case .payloadTooLarge: "This paper exceeds the gateway’s upload limit. Try a smaller scan or split the PDF."
        case .structuredOutputUnsupported: "This endpoint does not support the requested marking response format."
        case .http(let status, let detail):
            switch status {
            case 401, 403:
                "The AI provider rejected the API key (\(status)). Check it in Settings → AI Provider."
            case 402:
                "The provider account has no credit left."
            case 404:
                "This Gemini model is unavailable for your account. Try the other model in Settings → AI Provider."
            default:
                detail.isEmpty ? "Gemini request failed with HTTP \(status)." : "AI provider error \(status): \(detail)"
            }
        case .outputTruncated(let model):
            "Gemini (\(model)) ran out of space before finishing the response. Try a shorter paper or switch models in Settings → AI Provider."
        case .emptyResponse: "The AI provider returned no content."
        case .badJSON(let underlying): "The AI response was not valid JSON: \(underlying)"
        case .missingAPIKey:
            "Add an API key for your selected endpoint in Settings → AI Provider, then try again."
        case .consentRequired:
            "Review where papers are sent in Settings → AI Provider and enable AI marking, then try again."
        }
    }
}

/// Historical name kept as a typealias so existing call sites can spell the
/// error `ProviderError` without caring which adapter threw it.
typealias ProviderError = AIProviderError

// MARK: - Mock provider (offline demo + tests)

/// Deterministic offline provider: parses question lines out of the OCR text
/// and fabricates plausible marks. Lets the full pipeline run without network.
struct MockMarkingProvider: AIMarkingProvider {
    func normaliseScheme(
        blankPages: [PagePayload],
        schemePages: [PagePayload],
        paperLanguage: PaperLanguage
    ) async throws -> SchemeExtraction {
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
        studentName: String,
        paperLanguage: PaperLanguage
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
            // A multiple-choice row is one letter: the demo must show 0 or
            // max_mark, never the half mark a written answer can earn.
            if let key = Self.multipleChoiceKey(spec) {
                let letters: [Character] = ["A", "B", "C", "D", "E"]
                let keyIndex = letters.firstIndex(of: key) ?? 0
                // Roll 1 is a wrong letter here, not a method mark: a chosen
                // option has no working to credit.
                let correct = roll == 0
                let offset = 1 + (index + seed) % (letters.count - 1)
                let chosen = correct ? key : letters[(keyIndex + offset) % letters.count]
                results.append(MarkedQuestion(
                    questionRef: spec.questionRef,
                    pageIndex: spec.blankPageIndex,
                    anchorX: spec.anchorX,
                    anchorY: spec.anchorY,
                    awardedMark: correct ? spec.maxMark : 0,
                    maxMark: spec.maxMark,
                    feedback: correct
                        ? "Chose \(chosen) — correct."
                        : "Chose \(chosen); the scheme's key is \(key).",
                    confidence: correct ? "high" : "low"
                ))
                continue
            }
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

    /// The key of a multiple-choice row, or nil for a written answer.
    ///
    /// The declared kind wins, then the old one-mark-one-letter rule that
    /// `MultipleChoiceMarker` applies. A Chinese scheme labels its key
    /// (「答案：C」) rather than printing a bare letter, so the label is
    /// folded away here too — otherwise a demo paper's Section A would show
    /// half marks for what can only be 0 or full credit.
    private static func multipleChoiceKey(_ spec: ExtractedQuestion) -> Character? {
        // One parser for the whole app: a demo paper must agree with the real
        // marker about what 「答案：C」 means.
        if spec.questionKind == .multipleChoice {
            return MultipleChoiceMarker.letter(in: spec.answerKey ?? "")
                ?? MultipleChoiceMarker.letter(in: spec.modelAnswer)
        }
        guard spec.questionKind == .auto, spec.maxMark <= 1.001 else { return nil }
        return MultipleChoiceMarker.letter(in: spec.modelAnswer)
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

    static func make(config: AIProviderConfig? = nil) -> AIMarkingProvider {
        if usesMockProvider {
            return MockMarkingProvider()
        }
        return GeminiMarkingProvider(config: config ?? .current())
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

import Foundation

/// A gate that lets at most `limit` callers through at once.
///
/// Recognition is the slowest part of an import and the easiest to stampede:
/// two papers marked in parallel, each uploading twenty pages, is forty
/// requests against an endpoint that starts answering 429 after a handful.
/// The gate holds the rest rather than letting the provider reject them.
actor AsyncGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
        // The releasing call handed its slot straight over; claiming it here
        // keeps `active` counting callers, not releases.
        active += 1
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}

/// Reads one page with DeepSeek's OCR endpoint.
///
/// Vision is a good geometry engine and a poor reader on this material. On the
/// pilot worksheet it returned `1. (` for `1. C`, `8.0` for `8. D`, dropped two
/// letters outright and turned "eye strain" into "eye sthain" — eleven of
/// fifteen multiple-choice letters right. The same page sent to
/// `POST /v1/tools/ocr` came back with fifteen of fifteen and the handwriting
/// as clean English, which is the text the marking prompt needs in order to
/// read the student's answer rather than our guess at it.
///
/// Coordinates still come from Vision: the endpoint returns one box per block,
/// not per line, and the canvas is tuned to Vision's line boxes. Only the text
/// is taken from here.
///
/// Best effort by design. A missing key, a busy account, a slow upload or an
/// unexpected payload returns nil and the caller keeps the on-device
/// transcript. A paper must never fail to mark because an optional extra pass
/// failed.
final class DeepSeekOCRService {
    static let shared = DeepSeekOCRService()

    /// DeepSeek accepts a document up to 100 MiB and 1,000 pages, but one page
    /// at a time keeps the request inside the 180-second ceiling and lets a
    /// page's transcript be cached the moment it lands.
    private static let path = "/v1/tools/ocr"

    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let gate: AsyncGate

    init(
        maxConcurrent: Int = 2,
        send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await URLSession.shared.data(for: request)
        }
    ) {
        self.send = send
        self.gate = AsyncGate(limit: maxConcurrent)
    }

    /// True when the teacher has the one provider whose key also unlocks OCR.
    /// Gemini and custom endpoints have no equivalent route here, and the
    /// consent copy names api.deepseek.com only when DeepSeek is the provider.
    static var isAvailable: Bool {
        AIProviderSettings.activeProvider == .deepseek
            && AIKeyStore.key(for: .deepseek) != nil
    }

    /// The recognised text of one page, or nil when the pass could not run.
    func transcript(forPageJPEG jpeg: Data, pageIndex: Int) async -> String? {
        guard let key = AIKeyStore.key(for: .deepseek) else { return nil }
        let base = AIProviderSettings.baseURL(for: .deepseek)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base.hasSuffix("/") ? base + String(Self.path.dropFirst()) : base + Self.path)
        else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Upload, recognition and the reply all have to fit inside the
        // provider's 180-second limit; anything slower is a page to retry
        // later, not a page to wait on.
        request.timeoutInterval = 200
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(jpeg: jpeg, boundary: boundary, filename: "page_\(pageIndex).jpg")

        await gate.acquire()
        defer { Task { await gate.release() } }

        do {
            let (data, response) = try await send(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else { return nil }
            return try Self.transcript(from: data)
        } catch {
            NSLog("DeepSeek OCR page=%d failed: %@", pageIndex, error.localizedDescription)
            return nil
        }
    }

    // MARK: - Wire format

    /// The multipart body the endpoint expects: one `purpose` field and one
    /// `file`. It rejects any other field with a 400, so this is the whole
    /// shape rather than a general-purpose form builder.
    static func multipartBody(jpeg: Data, boundary: String, filename: String) -> Data {
        var body = Data()
        func text(_ string: String) { body.append(Data(string.utf8)) }

        text("--\(boundary)\r\n")
        text("Content-Disposition: form-data; name=\"purpose\"\r\n\r\n")
        text("text_recognition\r\n")

        text("--\(boundary)\r\n")
        text("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        text("Content-Type: image/jpeg\r\n\r\n")
        body.append(jpeg)
        text("\r\n--\(boundary)--\r\n")
        return body
    }

    private struct Payload: Decodable {
        struct Page: Decodable {
            let index: Int
            let text: String
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case index, text
                case finishReason = "finish_reason"
            }
        }

        let pages: [Page]
    }

    /// Pulls the page's text out of the response.
    ///
    /// `finish_reason == "length"` still returns the part the model managed:
    /// a truncated but correct transcript beats a transcript that is wrong in
    /// the middle of a sentence.
    static func transcript(from data: Data) throws -> String {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let text = payload.pages.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw OCRFailure.empty }
        return text
    }

    enum OCRFailure: LocalizedError {
        case empty

        var errorDescription: String? { "The recognition returned no text." }
    }
}

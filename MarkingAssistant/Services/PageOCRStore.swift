import Foundation

/// OCR lines for a page, on demand.
///
/// The import pipeline already writes `ocr_page_<n>.json` beside each
/// submission, so most pages cost one file read. Pages imported before OCR
/// was persisted (or demo runs launched with `-skipDemoOCR`) are recognised
/// lazily the first time something needs their line boxes, and the result is
/// saved where the pipeline would have put it.
///
/// Actors make this a single flight per page: a dozen cards asking about the
/// same page at once share one recognition pass.
actor PageOCRStore {
    static let shared = PageOCRStore()

    private var cache: [String: [OCRTextBlock]] = [:]
    private var inFlight: [String: Task<[OCRTextBlock], Never>] = [:]

    func blocks(for page: SubmissionPage) async -> [OCRTextBlock] {
        guard let submission = page.submission else { return [] }
        // Snapshot the paper's scripts before the Task: the models are not
        // Sendable, so only the strings cross into the recognition.
        let languages = page.submission?.assignment?.paperLanguage.ocrLanguages
            ?? PaperLanguage.english.ocrLanguages
        let key = "\(submission.id.uuidString)#\(page.pageIndex)"
        if let cached = cache[key] { return cached }
        if let existing = inFlight[key] { return await existing.value }

        let submissionDirectory = FileStorageManager.shared
            .resolve(submission.localPdfRelativePath)
            .deletingLastPathComponent()
        let relativePath = page.imageRelativePath
        let pageIndex = page.pageIndex

        let task = Task<[OCRTextBlock], Never> {
            if let stored = LocalOCRService.shared.loadPage(
                directory: submissionDirectory,
                pageIndex: pageIndex
            ) {
                return stored.blocks
            }
            // Recognition needs pixels, not the whole paper: the stored JPEG
            // is ample for printed question numbers.
            guard let image = PDFProcessingService.shared.loadPageImage(relativePath: relativePath),
                  let result = try? await LocalOCRService.shared.recognizeText(
                      in: image,
                      pageIndex: pageIndex,
                      languages: languages
                  )
            else { return [] }
            try? LocalOCRService.shared.save([result], directory: submissionDirectory)
            return result.blocks
        }
        inFlight[key] = task
        let blocks = await task.value
        inFlight[key] = nil
        cache[key] = blocks
        return blocks
    }
}

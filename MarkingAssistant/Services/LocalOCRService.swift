import Foundation
import PDFKit
import UIKit
@preconcurrency import Vision

/// One recognised text block, normalized to the page with a top-left origin.
struct OCRTextBlock: Codable, Hashable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct OCRPageResult: Codable, Hashable {
    let pageIndex: Int
    let blocks: [OCRTextBlock]
    let fullText: String
    /// Mean Vision confidence for the page (0…1). Nil on results written
    /// before this was recorded. Low values flag handwriting the recogniser
    /// struggled with — a page not to trust for auto-marking.
    var meanConfidence: Double?
}

/// On-device Vision OCR that assists the AI with exact page text and coordinates.
final class LocalOCRService {
    static let shared = LocalOCRService()

    /// Recognises one page in the scripts the paper is actually printed in.
    ///
    /// The default is the English paper's order, because every paper before
    /// `PaperLanguage` existed was read that way and the fallback keeps a
    /// Chinese name or an English instruction line legible. The two Chinese
    /// scripts are never requested together: Vision treats `zh-Hant` and
    /// `zh-Hans` as competing models for the same characters rather than as a
    /// fallback, so asking for both is how a 繁體 paper comes back 简体. Callers
    /// that know the paper's language pass `PaperLanguage.ocrLanguages`.
    func recognizeText(
        in image: UIImage,
        pageIndex: Int,
        languages: [String] = ["en-US", "zh-Hant"]
    ) async throws -> OCRPageResult {
        guard let cgImage = image.cgImage else {
            throw NSError(domain: "OCR", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No CGImage available"])
        }

        let observations: [VNRecognizedTextObservation] = try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let results = (request.results as? [VNRecognizedTextObservation]) ?? []
                continuation.resume(returning: results)
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = languages
            // Off on purpose: language correction snaps handwriting toward
            // dictionary words, which on maths work turns digits, operators
            // and "x" into plausible English. Raw candidates are better for a
            // marking prompt.
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        var blocks: [OCRTextBlock] = []
        var confidences: [Float] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            // Vision hands back a bottom-left rect; every consumer of these
            // blocks (placement, bands, notes, export) works in top-left page
            // fractions. One mapper, one flip — an inline "1 - y" here is how
            // the paper and the exported PDF drift apart.
            let box = PageCoordinateMapper.fromVision(observation.boundingBox)
            blocks.append(OCRTextBlock(
                // "1. C" is read as "1. (" and "А" is the Cyrillic one; the
                // repair is cheap and every consumer of the text benefits.
                text: OCRTextRepair.repair(candidate.string),
                x: Double(box.x),
                y: Double(box.y),
                width: Double(box.width),
                height: Double(box.height)
            ))
            confidences.append(candidate.confidence)
        }
        blocks.sort { $0.y < $1.y }
        let fullText = blocks.map(\.text).joined(separator: "\n")
        let meanConfidence = confidences.isEmpty
            ? 0
            : Double(confidences.reduce(0, +)) / Double(confidences.count)
        return OCRPageResult(
            pageIndex: pageIndex,
            blocks: blocks,
            fullText: fullText,
            meanConfidence: meanConfidence
        )
    }

    /// Runs OCR over a list of page images, returning results in page order.
    /// Demo/seed data uses this — it already holds the images for saving.
    func recognizePages(
        _ images: [UIImage],
        languages: [String] = ["en-US", "zh-Hant"]
    ) async throws -> [OCRPageResult] {
        var results: [OCRPageResult] = []
        for (index, image) in images.enumerated() {
            results.append(try await recognizeText(in: image, pageIndex: index, languages: languages))
        }
        return results
    }

    /// OCRs a PDF one page at a time.
    ///
    /// Each page is rendered at `ocrLongEdge` for recognition, and that one
    /// render is the source of both jobs: Vision reads it, and `handlePage`
    /// (when supplied) gets the same bitmap scaled to storage size via
    /// `downscaled` — the PDF page is never rasterised a second time. The
    /// document is opened once for the whole paper rather than once per page.
    ///
    /// Only that one page is alive at any moment — a 30-script import no longer
    /// holds the whole class in memory, and the extra recognition pixels are
    /// discarded before the next page starts.
    ///
    /// Returns the OCR results so the caller can persist them once at the end.
    @discardableResult
    func recognizePages(
        ofPDFAt url: URL,
        pageCount: Int,
        ocrLongEdge: CGFloat = PDFProcessingService.ocrLongEdge,
        storedLongEdge: CGFloat = PDFProcessingService.storedLongEdge,
        languages: [String] = ["en-US", "zh-Hant"],
        handlePage: ((Int, UIImage, OCRPageResult) throws -> Void)? = nil
    ) async throws -> [OCRPageResult] {
        guard let document = PDFDocument(url: url) else { return [] }
        var results: [OCRPageResult] = []
        for index in 0..<pageCount {
            let started = CFAbsoluteTimeGetCurrent()
            // The raster is 2000 px on a 3 GB iPad. PDFKit allocates scratch
            // around every thumbnail; the pool releases it as this page is
            // rasterised rather than when the whole paper is done. OCR itself
            // cannot sit in the pool — it awaits — so only the synchronous
            // bitmap work is wrapped.
            guard let page = autoreleasepool(invoking: {
                PDFProcessingService.shared.rasterizePage(
                    in: document,
                    index: index,
                    longEdge: ocrLongEdge
                )
            }) else { continue }

            let ocr = try await recognizeText(in: page, pageIndex: index, languages: languages)
            if let handlePage {
                try autoreleasepool {
                    let stored = PDFProcessingService.shared.downscaled(page, longEdge: storedLongEdge)
                    try handlePage(index, stored, ocr)
                }
            }
            results.append(ocr)

            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            NSLog(
                "OCR page=%d px=%dx%d ms=%d conf=%.2f",
                index,
                Int(page.size.width),
                Int(page.size.height),
                ms,
                ocr.meanConfidence ?? -1
            )
            // `page` and `stored` fall out of scope here: one page in memory.
        }
        return results
    }

    // MARK: - Persistence

    func save(_ results: [OCRPageResult], directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for result in results {
            let data = try JSONEncoder().encode(result)
            try data.write(to: directory.appendingPathComponent("ocr_page_\(result.pageIndex).json"), options: .atomic)
        }
    }

    func loadResults(directory: URL, pageCount: Int) -> [OCRPageResult] {
        (0..<pageCount).compactMap { loadPage(directory: directory, pageIndex: $0) }
    }

    /// One page's stored OCR, read directly — cropping needs a single page's
    /// lines far more often than a whole paper's.
    func loadPage(directory: URL, pageIndex: Int) -> OCRPageResult? {
        let url = directory.appendingPathComponent("ocr_page_\(pageIndex).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OCRPageResult.self, from: data)
    }
}

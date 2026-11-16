import Foundation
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
}

/// On-device Vision OCR that assists the AI with exact page text and coordinates.
final class LocalOCRService {
    static let shared = LocalOCRService()

    func recognizeText(in image: UIImage, pageIndex: Int) async throws -> OCRPageResult {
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
            request.recognitionLanguages = ["en-US", "zh-Hant"]
            request.usesLanguageCorrection = true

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
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox // bottom-left origin, normalized
            blocks.append(OCRTextBlock(
                text: candidate.string,
                x: Double(box.minX),
                y: Double(1 - box.maxY), // convert to top-left origin
                width: Double(box.width),
                height: Double(box.height)
            ))
        }
        blocks.sort { $0.y < $1.y }
        let fullText = blocks.map(\.text).joined(separator: "\n")
        return OCRPageResult(pageIndex: pageIndex, blocks: blocks, fullText: fullText)
    }

    /// Runs OCR over a list of page images, returning results in page order.
    func recognizePages(_ images: [UIImage]) async throws -> [OCRPageResult] {
        var results: [OCRPageResult] = []
        for (index, image) in images.enumerated() {
            results.append(try await recognizeText(in: image, pageIndex: index))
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
        (0..<pageCount).compactMap { index in
            let url = directory.appendingPathComponent("ocr_page_\(index).json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(OCRPageResult.self, from: data)
        }
    }
}

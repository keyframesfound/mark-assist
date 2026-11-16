import Foundation
import PDFKit
import UIKit

/// Reference marking schemes attached to a profile (past years' HKDSE
/// schemes, examiner reports, school exemplars). The teacher uploads PDFs,
/// "Analyse" distils them into a compact Markdown guide, and that guide is
/// folded into the marking prompt alongside the profile's instructions.
enum ProfileReferenceService {
    /// Hard cap on extracted text so the request stays inside the model's
    /// context window; later sources are truncated rather than dropped whole.
    static let maxTextCharacters = 60_000
    /// When a PDF has no text layer (a scan), at most this many pages are
    /// sent as images instead.
    static let maxImagePages = 15

    // MARK: Import / remove

    static func importPDF(from url: URL, profile: MarkingProfile) throws -> ProfileReferenceFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let directory = FileStorageManager.shared.profileReferencesDirectory(profile.id)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "pdf" : url.pathExtension
        var destination = directory.appendingPathComponent("\(base).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(base) \(suffix).\(ext)")
            suffix += 1
        }

        let data = try Data(contentsOf: url)
        try data.write(to: destination, options: .atomic)

        return ProfileReferenceFile(
            id: UUID(),
            name: destination.lastPathComponent,
            relativePath: "ProfileReferences/\(profile.id.uuidString)/\(destination.lastPathComponent)",
            addedAt: Date()
        )
    }

    static func remove(_ file: ProfileReferenceFile) {
        try? FileManager.default.removeItem(at: FileStorageManager.shared.resolve(file.relativePath))
    }

    // MARK: Extraction

    /// All readable text from the attached PDFs, with a source header per file.
    static func combinedText(for files: [ProfileReferenceFile]) -> String {
        var chunks: [String] = []
        var total = 0
        for file in files {
            let url = FileStorageManager.shared.resolve(file.relativePath)
            guard let document = PDFDocument(url: url) else { continue }
            var text = ""
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index), let pageText = page.string else { continue }
                text += pageText + "\n"
                if text.count >= maxTextCharacters { break }
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            let header = "\n\n# SOURCE: \(file.name)\n"
            if total + cleaned.count > maxTextCharacters {
                let remaining = Swift.max(maxTextCharacters - total, 0)
                chunks.append(header + String(cleaned.prefix(remaining)))
                break
            }
            chunks.append(header + cleaned)
            total += cleaned.count
        }
        return chunks.joined()
    }

    /// Renders the first pages of the attached PDFs to images — the fallback
    /// for scanned schemes with no text layer.
    static func renderedPages(for files: [ProfileReferenceFile], limit: Int = maxImagePages) -> [PagePayload] {
        var payloads: [PagePayload] = []
        for file in files {
            let url = FileStorageManager.shared.resolve(file.relativePath)
            guard let document = PDFDocument(url: url) else { continue }
            for index in 0..<document.pageCount {
                if payloads.count >= limit { return payloads }
                guard let page = document.page(at: index) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                let scale = 1400 / bounds.width
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                let image = page.thumbnail(of: size, for: .mediaBox)
                guard let data = image.jpegData(compressionQuality: 0.85) else { continue }
                payloads.append(PagePayload(
                    pageIndex: payloads.count,
                    jpegBase64: data.base64EncodedString(),
                    ocrFullText: "",
                    ocrBlocks: []
                ))
            }
        }
        return payloads
    }

    // MARK: Analysis

    /// Distils the attached schemes into a Markdown reference guide and
    /// writes a visible `reference.md` beside the source PDFs.
    static func analyse(profileID: UUID, files: [ProfileReferenceFile]) async throws -> String {
        let text = combinedText(for: files)
        let images = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? renderedPages(for: files)
            : []
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else {
            throw AnalysisError.noContent
        }

        let provider = OpenAICompatibleProvider(config: .current())
        let guidance = try await provider.guidanceFromReferences(text: text, images: images)
        let trimmed = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AnalysisError.emptyResult }

        let directory = FileStorageManager.shared.profileReferencesDirectory(profileID)
        try? Data(trimmed.utf8).write(
            to: directory.appendingPathComponent("reference.md"),
            options: .atomic
        )
        return trimmed
    }

    enum AnalysisError: LocalizedError {
        case noContent
        case emptyResult

        var errorDescription: String? {
            switch self {
            case .noContent: "These PDFs contain no readable text or pages."
            case .emptyResult: "The AI returned an empty reference guide. Try again."
            }
        }
    }
}

import Foundation
import SwiftData
import UIKit

/// Copies a chosen PDF into the assignment's on-disk layout, rasterises pages,
/// runs OCR, and updates the SwiftData record. Accepts either a local file URL
/// (file importer) or raw bytes (a Google Drive download) — both land in the
/// same `master/<kind>/` layout the AI payload builder reads from.
enum AssignmentDocumentLoader {
    enum DocKind: String {
        case blankPaper
        case scheme

        var directoryName: String {
            switch self {
            case .blankPaper: "blank_paper"
            case .scheme: "scheme"
            }
        }

        var fileName: String {
            switch self {
            case .blankPaper: "blank_paper.pdf"
            case .scheme: "scheme.pdf"
            }
        }
    }

    @discardableResult
    static func importMasterDoc(
        from sourceURL: URL,
        kind: DocKind,
        assignment: Assignment
    ) async throws -> Int {
        let started = sourceURL.startAccessingSecurityScopedResource()
        defer { if started { sourceURL.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: sourceURL)
        return try await importMasterDoc(data: data, kind: kind, assignment: assignment)
    }

    @discardableResult
    static func importMasterDoc(
        data: Data,
        kind: DocKind,
        assignment: Assignment
    ) async throws -> Int {
        let assignmentDir = FileStorageManager.shared.assignmentDirectory(assignment.id)
        let masterDir = assignmentDir.appendingPathComponent("master/\(kind.directoryName)", isDirectory: true)
        try FileManager.default.createDirectory(at: masterDir, withIntermediateDirectories: true)

        // Replace any previous copy.
        let contents = (try? FileManager.default.contentsOfDirectory(at: masterDir, includingPropertiesForKeys: nil)) ?? []
        for item in contents where item.pathExtension.lowercased() == "pdf" {
            try? FileManager.default.removeItem(at: item)
        }

        let destination = masterDir.appendingPathComponent(kind.fileName)
        try data.write(to: destination, options: .atomic)

        let pageCount = PDFProcessingService.shared.pageCount(of: destination)
        // The master documents are in the paper's own language, so read the
        // scripts here and carry the array: the SwiftData model is not Sendable
        // and must not follow the value into the OCR loop.
        let ocrLanguages = assignment.paperLanguage.ocrLanguages

        // Replace stored page images.
        let imageFiles = (try? FileManager.default.contentsOfDirectory(at: masterDir, includingPropertiesForKeys: nil)) ?? []
        for item in imageFiles where item.pathExtension.lowercased() == "jpg" {
            try? FileManager.default.removeItem(at: item)
        }

        // OCR now so the AI payload is ready later (also powers the rubric
        // job). Pages are handled one at a time: recognised at handwriting
        // resolution, stored at payload resolution, then released.
        let ocrResults = try await LocalOCRService.shared.recognizePages(
            ofPDFAt: destination,
            pageCount: pageCount,
            languages: ocrLanguages
        ) { index, image, _ in
            try PDFProcessingService.shared.saveJPEG(
                image,
                toRelative: "Assignments/\(assignment.id.uuidString)/master/\(kind.directoryName)/page_\(index).jpg"
            )
        }
        try LocalOCRService.shared.save(ocrResults, directory: masterDir)

        await MainActor.run {
            switch kind {
            case .blankPaper:
                assignment.blankPaperRelativePath = "Assignments/\(assignment.id.uuidString)/master/blank_paper/blank_paper.pdf"
                assignment.blankPaperPageCount = pageCount
                // The paper decides where its own total goes. Resolving it
                // here means the canvas and the PDF never have to guess, and
                // a blank version replaced on Drive re-resolves it.
                assignment.totalFieldRect = ocrResults
                    .sorted { $0.pageIndex < $1.pageIndex }
                    .first
                    .flatMap { PaperTotal.field(in: $0.blocks) }
            case .scheme:
                assignment.schemeRelativePath = "Assignments/\(assignment.id.uuidString)/master/scheme/scheme.pdf"
            }
        }
        return pageCount
    }
}

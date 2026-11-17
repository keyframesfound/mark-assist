import Foundation
import PencilKit
import SwiftData
import UIKit

/// Everything one marked-PDF render needs, copied out of SwiftData so the
/// render can run off the main thread. No model references — values only.
struct MarkedPDFJob: Sendable {
    struct Page: Sendable {
        let imagePath: String?
        let drawingData: Data?
        let results: [Mark]
        let isTitlePage: Bool
    }

    struct Mark: Sendable {
        let questionRef: String
        let anchorX: Double
        let anchorY: Double
        let finalMark: Double
        let maxMark: Double
        let feedback: String
    }

    let pages: [Page]
    let total: Double
    let maxTotal: Double
}

/// Renders flattened marked PDFs, bundles exports, and writes back to Drive.
enum ExportService {
    // MARK: Marked PDF rendering (plan §5.4)

    /// Flattened PDF: original pages + Pencil annotations + **accepted** marks
    /// in red-pen style + a total box on page 1. Rejected and still-undecided
    /// questions are deliberately left off — the PDF only ever shows what the
    /// teacher has approved. Review highlights are not drawn at all.
    ///
    /// Snapshots the models, then renders. Callers that need the freeze gone
    /// should do the two steps themselves and push `renderMarkedPDF(_:)` onto
    /// a background task.
    static func renderMarkedPDF(for submission: Submission, assignment: Assignment) -> Data? {
        guard let job = makeMarkedPDFJob(for: submission, assignment: assignment) else { return nil }
        return renderMarkedPDF(job)
    }

    /// Reads the models into a plain job. Run this on the main actor — SwiftData
    /// models are only touched here.
    static func makeMarkedPDFJob(for submission: Submission, assignment: Assignment) -> MarkedPDFJob? {
        let pages = submission.pages.sorted { $0.pageIndex < $1.pageIndex }
        guard !pages.isEmpty else { return nil }

        let confirmed = submission.results.filter { $0.state == .confirmed }
        let jobPages = pages.map { page in
            let marks = confirmed
                .filter { $0.pageIndex == page.pageIndex }
                .map {
                    MarkedPDFJob.Mark(
                        questionRef: $0.questionRef,
                        anchorX: $0.anchorX,
                        anchorY: $0.anchorY,
                        finalMark: $0.finalMark,
                        maxMark: $0.maxMark,
                        feedback: $0.teacherFeedback
                    )
                }
            return MarkedPDFJob.Page(
                imagePath: page.imageRelativePath,
                drawingData: page.pkDrawingData,
                results: marks,
                isTitlePage: page.pageIndex == 0
            )
        }
        return MarkedPDFJob(pages: jobPages, total: submission.totalFinalMark, maxTotal: assignment.maxTotal)
    }

    /// Does the rasterising. Safe off the main thread: no SwiftData, no models.
    static func renderMarkedPDF(_ job: MarkedPDFJob) -> Data? {
        var pagePairs: [(base: UIImage, overlay: UIImage?)] = []
        for page in job.pages {
            guard let path = page.imagePath,
                  let base = PDFProcessingService.shared.loadPageImage(relativePath: path) else { continue }
            let overlay = renderOverlay(for: page, pageSize: base.size, total: job.total, maxTotal: job.maxTotal)
            pagePairs.append((base, overlay))
        }
        guard !pagePairs.isEmpty else { return nil }
        return PDFProcessingService.shared.renderFlattenedPDF(pages: pagePairs)
    }

    private static func renderOverlay(
        for page: MarkedPDFJob.Page,
        pageSize: CGSize,
        total: Double,
        maxTotal: Double
    ) -> UIImage? {
        let needsOverlay = page.drawingData != nil || !page.results.isEmpty || page.isTitlePage
        guard needsOverlay else { return nil }

        let renderer = UIGraphicsImageRenderer(size: pageSize)
        return renderer.image { context in
            if let drawingData = page.drawingData, let drawing = try? PKDrawing(data: drawingData) {
                let image = drawing.image(from: CGRect(origin: .zero, size: pageSize), scale: 1.0)
                image.draw(at: .zero)
            }

            // Accepted marks in red-pen style (plan: #D32F2F at anchor).
            for mark in page.results {
                let color = UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1)
                let text = NSMutableAttributedString()
                let fontSize = pageSize.width * 0.024
                text.append(NSAttributedString(
                    string: "✓ \(mark.questionRef) \(Format.mark(mark.finalMark))/\(Format.mark(mark.maxMark))  ",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: fontSize, weight: .black),
                        .foregroundColor: color,
                    ]
                ))
                if !mark.feedback.isEmpty {
                    text.append(NSAttributedString(
                        string: mark.feedback,
                        attributes: [
                            .font: UIFont.italicSystemFont(ofSize: fontSize * 0.8),
                            .foregroundColor: color,
                        ]
                    ))
                }
                let boxSize = text.size()
                let origin = CGPoint(
                    x: CGFloat(mark.anchorX) * pageSize.width,
                    y: CGFloat(mark.anchorY) * pageSize.height
                )
                // Keep the badge inside the page.
                let clampedX = min(origin.x, pageSize.width - boxSize.width - 8)
                let clampedY = min(max(origin.y, 8), pageSize.height - boxSize.height - 8)
                text.draw(at: CGPoint(x: max(8, clampedX), y: clampedY))
            }

            // Summary score box on page 1.
            if page.isTitlePage {
                let text = NSAttributedString(
                    string: "Total: \(Format.mark(total)) / \(Format.mark(maxTotal))",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: pageSize.width * 0.030, weight: .bold),
                        .foregroundColor: UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1),
                    ]
                )
                let boxSize = CGSize(width: text.size().width + 28, height: text.size().height + 16)
                let boxOrigin = CGPoint(x: pageSize.width - boxSize.width - 24, y: 24)
                let boxRect = CGRect(origin: boxOrigin, size: boxSize)

                UIColor.white.setFill()
                UIBezierPath(roundedRect: boxRect, cornerRadius: 8).fill()
                UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1).setStroke()
                let border = UIBezierPath(roundedRect: boxRect, cornerRadius: 8)
                border.lineWidth = 2
                border.stroke()
                text.draw(at: CGPoint(x: boxOrigin.x + 14, y: boxOrigin.y + 8))
                _ = context
            }
        }
    }

    // MARK: Bundle export

    /// Writes the CSV + one marked PDF per decided submission into a temp
    /// directory, zips everything, and returns the shareable URLs.
    @MainActor
    static func exportAll(for assignment: Assignment) throws -> (csvURL: URL, zipURL: URL, pdfCount: Int) {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export-\(assignment.id.uuidString.prefix(8))-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        // CSV.
        let csvURL = tempRoot.appendingPathComponent(CSVExportService.fileName(for: assignment))
        try CSVExportService.csvData(for: assignment).write(to: csvURL, options: .atomic)

        // Marked PDFs.
        var entries: [ZipWriter.Entry] = [ZipWriter.Entry(name: CSVExportService.fileName(for: assignment), data: CSVExportService.csvData(for: assignment))]
        var pdfCount = 0
        for submission in assignment.submissions.sorted(by: { $0.studentName < $1.studentName }) {
            guard submission.results.contains(where: { $0.state == .confirmed }) else { continue }
            guard let pdfData = renderMarkedPDF(for: submission, assignment: assignment) else { continue }
            let name = "\(submission.studentName).pdf"
            let url = tempRoot.appendingPathComponent(name)
            try pdfData.write(to: url, options: .atomic)
            entries.append(ZipWriter.Entry(name: name, data: pdfData))
            if submission.status == .reviewed {
                submission.status = .exported
            }
            pdfCount += 1
        }

        let zipURL = tempRoot.appendingPathComponent("\(assignment.title).zip")
        try ZipWriter.archive(entries: entries).write(to: zipURL, options: .atomic)

        return (csvURL, zipURL, pdfCount)
    }

    /// Writes marked PDFs + CSV back to the linked Drive folder's `Marked/`.
    /// Each student's PDF is replaced in place after the first upload, so the
    /// folder always holds one file per student.
    @MainActor
    static func uploadAllToDrive(for assignment: Assignment) async throws -> Int {
        var uploaded = 0
        let csvData = CSVExportService.csvData(for: assignment)
        try await GoogleDriveService.shared.upload(
            data: csvData,
            name: CSVExportService.fileName(for: assignment),
            mimeType: "text/csv",
            to: assignment.driveSubmissionsFolderId ?? "root",
            replaceFileID: nil
        )
        uploaded += 1

        for submission in assignment.submissions.sorted(by: { $0.studentName < $1.studentName }) {
            guard submission.results.contains(where: { $0.state == .confirmed }) else { continue }
            guard let pdfData = renderMarkedPDF(for: submission, assignment: assignment) else { continue }
            let fileID = try await GoogleDriveService.shared.uploadMarkedPDF(
                data: pdfData,
                studentName: submission.studentName,
                assignment: assignment,
                replaceFileID: submission.driveMarkedFileId
            )
            submission.driveMarkedFileId = fileID
            if submission.status == .reviewed {
                submission.status = .exported
            }
            uploaded += 1
        }
        return uploaded
    }
}

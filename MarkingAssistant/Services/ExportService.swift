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
    /// Where the paper prints its own total field, page-normalized. Nil means
    /// the top-right whitespace.
    let totalField: CGRect?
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
        return MarkedPDFJob(
            pages: jobPages,
            total: submission.totalFinalMark,
            maxTotal: assignment.maxTotal,
            totalField: assignment.totalFieldRect
        )
    }

    /// Does the rasterising. Safe off the main thread: no SwiftData, no models.
    static func renderMarkedPDF(_ job: MarkedPDFJob) -> Data? {
        var pagePairs: [(base: UIImage, overlay: UIImage?)] = []
        for page in job.pages {
            guard let path = page.imagePath,
                  let base = PDFProcessingService.shared.loadPageImage(relativePath: path) else { continue }
            let overlay = renderOverlay(
                for: page,
                pageSize: base.size,
                total: job.total,
                maxTotal: job.maxTotal,
                totalField: job.totalField
            )
            pagePairs.append((base, overlay))
        }
        guard !pagePairs.isEmpty else { return nil }
        return PDFProcessingService.shared.renderFlattenedPDF(pages: pagePairs)
    }

    private static func renderOverlay(
        for page: MarkedPDFJob.Page,
        pageSize: CGSize,
        total: Double,
        maxTotal: Double,
        totalField: CGRect?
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

            // The total, in the paper's own field when it prints one and in
            // the top-right whitespace when it does not. `PaperTotal` decides
            // the rect, and the canvas draws the same number in the same spot.
            if page.isTitlePage {
                // Inside a printed field the text is sized to that field; in
                // the corner it uses the old summary size.
                let fontSize: CGFloat
                if let totalField {
                    fontSize = max(totalField.height * pageSize.height * 0.72, 10)
                } else {
                    fontSize = pageSize.width * 0.030
                }
                let text = NSAttributedString(
                    string: PaperTotal.text(total: total, maxTotal: maxTotal, field: totalField),
                    attributes: [
                        .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                        .foregroundColor: UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1),
                    ]
                )
                let textSize = text.size()
                let rect = PaperTotal.rect(
                    field: totalField,
                    pageSize: pageSize,
                    textSize: textSize
                )
                text.draw(at: rect.origin)
                _ = context
            }
        }
    }

    // MARK: Bundle export

    /// One student's render, snapped out of SwiftData so the rasterising can
    /// happen off the main actor.
    private struct BundleJob: Sendable {
        let submissionID: UUID
        let studentName: String
        let job: MarkedPDFJob
    }

    private struct BundleOutcome: Sendable {
        let pdfCount: Int
        let exportedIDs: Set<UUID>
    }

    /// Writes the CSV + one marked PDF per decided submission into a temp
    /// directory, zips everything, and returns the shareable URLs.
    ///
    /// Snapshots the models on the main actor, then rasterises, writes and
    /// CRC32s the archive in a detached task — one call used to do all of that
    /// on the main thread, freezing the screen for as long as it took.
    @MainActor
    static func exportAll(for assignment: Assignment) async throws -> (csvURL: URL, zipURL: URL, pdfCount: Int) {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export-\(assignment.id.uuidString.prefix(8))-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        let csvName = CSVExportService.fileName(for: assignment)
        let csvURL = tempRoot.appendingPathComponent(csvName)
        let zipURL = tempRoot.appendingPathComponent("\(assignment.title).zip")

        // Models are read here and only here. CSV text and render jobs are
        // plain values from this point on.
        let csvData = CSVExportService.csvData(for: assignment)
        var jobs: [BundleJob] = []
        for submission in assignment.submissions.sorted(by: { $0.studentName < $1.studentName }) {
            guard submission.results.contains(where: { $0.state == .confirmed }) else { continue }
            guard let job = makeMarkedPDFJob(for: submission, assignment: assignment) else { continue }
            jobs.append(BundleJob(submissionID: submission.id, studentName: submission.studentName, job: job))
        }

        let outcome = try await Task.detached(priority: .userInitiated) {
            try writeBundle(
                csvData: csvData,
                csvName: csvName,
                csvURL: csvURL,
                zipURL: zipURL,
                tempRoot: tempRoot,
                jobs: jobs
            )
        }.value

        for submission in assignment.submissions where outcome.exportedIDs.contains(submission.id) {
            if submission.status == .reviewed {
                submission.status = .exported
            }
        }

        return (csvURL, zipURL, outcome.pdfCount)
    }

    /// The file half of `exportAll`: no SwiftData, safe off the main thread.
    private static func writeBundle(
        csvData: Data,
        csvName: String,
        csvURL: URL,
        zipURL: URL,
        tempRoot: URL,
        jobs: [BundleJob]
    ) throws -> BundleOutcome {
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        try csvData.write(to: csvURL, options: .atomic)

        var entries: [ZipWriter.Entry] = [ZipWriter.Entry(name: csvName, data: csvData)]
        var exported: Set<UUID> = []
        for item in jobs {
            guard let pdfData = renderMarkedPDF(item.job) else { continue }
            let name = "\(item.studentName).pdf"
            try pdfData.write(to: tempRoot.appendingPathComponent(name), options: .atomic)
            entries.append(ZipWriter.Entry(name: name, data: pdfData))
            exported.insert(item.submissionID)
        }

        try ZipWriter.archive(entries: entries).write(to: zipURL, options: .atomic)
        return BundleOutcome(pdfCount: exported.count, exportedIDs: exported)
    }

    /// Writes marked PDFs + CSV back to the linked Drive folder's `Marked/`.
    /// Each student's PDF is replaced in place after the first upload, so the
    /// folder always holds one file per student.
    ///
    /// Renders are snapshotted up front and rasterised off the main actor; the
    /// uploads themselves stay here, since they write model state back.
    @MainActor
    static func uploadAllToDrive(for assignment: Assignment) async throws -> Int {
        var uploaded = 0
        let csvData = CSVExportService.csvData(for: assignment)
        let csvName = CSVExportService.fileName(for: assignment)
        let folderID = assignment.driveMarkedFolderId
            ?? assignment.driveSubmissionsFolderId
            ?? "root"

        var jobs: [BundleJob] = []
        for submission in assignment.submissions.sorted(by: { $0.studentName < $1.studentName }) {
            guard submission.results.contains(where: { $0.state == .confirmed }) else { continue }
            guard let job = makeMarkedPDFJob(for: submission, assignment: assignment) else { continue }
            jobs.append(BundleJob(submissionID: submission.id, studentName: submission.studentName, job: job))
        }

        try await GoogleDriveService.shared.upload(
            data: csvData,
            name: csvName,
            mimeType: "text/csv",
            to: folderID,
            replaceFileID: nil
        )
        uploaded += 1

        for item in jobs {
            let pdfData = await Task.detached(priority: .userInitiated) {
                renderMarkedPDF(item.job)
            }.value
            guard let pdfData else { continue }
            guard let submission = assignment.submissions.first(where: { $0.id == item.submissionID }) else { continue }
            let fileID = try await GoogleDriveService.shared.uploadMarkedPDF(
                data: pdfData,
                studentName: item.studentName,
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

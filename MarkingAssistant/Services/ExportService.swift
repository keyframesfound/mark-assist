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
        let boxes: [Box]
        let isTitlePage: Bool
    }

    /// One score box as it appears on the teacher's page: where it sits, the
    /// question it answers, and the score if one has been decided.
    struct Box: Sendable {
        let rect: CGRect
        let label: String
        let score: Double?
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
                boxes: scoreBoxes(for: page, in: submission),
                isTitlePage: page.pageIndex == 0
            )
        }
        return MarkedPDFJob(
            pages: jobPages,
            total: submission.liveTotal,
            maxTotal: assignment.maxTotal,
            totalField: assignment.totalFieldRect
        )
    }

    /// The page's score boxes, placed exactly as the canvas places them.
    ///
    /// The teacher's boxes are a pure function of the answers' anchors, the
    /// margin and the box size, so the export can ask the same question and
    /// get the same squares. The page's OCR blocks are empty on the canvas
    /// too, which is why both come out right-margin.
    private static func scoreBoxes(
        for page: SubmissionPage,
        in submission: Submission
    ) -> [MarkedPDFJob.Box] {
        let onPage = submission.results.filter { $0.pageIndex == page.pageIndex }
        guard !onPage.isEmpty else { return [] }
        let aspect = page.height / max(page.width, 1)
        let size = ScoreBox.sizeForMargin(blocks: [], margin: .right, pageAspect: aspect)
        let placements = ScoreBox.placements(
            for: onPage.map { ($0.questionRef, $0.anchorY) },
            margin: .right,
            size: size,
            minimumGap: ScoreBox.gap,
            bottomReserve: ScoreBox.gap
        )
        return placements.map { box in
            let result = onPage.first { $0.questionRef == box.questionRef }
            return MarkedPDFJob.Box(
                rect: box.rect,
                label: box.questionRef,
                score: result?.state == .confirmed ? result?.finalMark : nil
            )
        }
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
        let needsOverlay = page.drawingData != nil || !page.boxes.isEmpty || page.isTitlePage
        guard needsOverlay else { return nil }

        let renderer = UIGraphicsImageRenderer(size: pageSize)
        return renderer.image { context in
            if let drawingData = page.drawingData, let drawing = try? PKDrawing(data: drawingData) {
                let image = drawing.image(from: CGRect(origin: .zero, size: pageSize), scale: 1.0)
                image.draw(at: .zero)
            }

            // Each decided mark, printed in the score box the teacher saw —
            // the label on the box's top-left corner, the score in its middle.
            // No tick and no in-text mark: the box carries the result.
            for box in page.boxes {
                draw(box, pageSize: pageSize)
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

    private static let pen = UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1)

    private static func draw(_ box: MarkedPDFJob.Box, pageSize: CGSize) {
        let rect = CGRect(
            x: box.rect.minX * pageSize.width,
            y: box.rect.minY * pageSize.height,
            width: box.rect.width * pageSize.width,
            height: box.rect.height * pageSize.height
        )
        guard rect.width > 4, rect.height > 4 else { return }

        // The same dashed square the teacher sees on screen.
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 7)
        pen.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()

        // The question label, hanging on the top-left corner.
        let labelFont = UIFont.systemFont(ofSize: max(min(rect.height * 0.16, 10), 7), weight: .bold)
        let label = box.label as NSString
        let labelSize = label.size(withAttributes: [.font: labelFont])
        let labelRect = CGRect(
            x: rect.minX - 3,
            y: rect.minY - labelSize.height - 1,
            width: labelSize.width + 8,
            height: labelSize.height + 2
        )
        UIColor.white.withAlphaComponent(0.92).setFill()
        UIBezierPath(roundedRect: labelRect, cornerRadius: labelRect.height / 2).fill()
        pen.setStroke()
        let labelOutline = UIBezierPath(roundedRect: labelRect, cornerRadius: labelRect.height / 2)
        labelOutline.lineWidth = 0.5
        labelOutline.stroke()
        label.draw(
            at: CGPoint(x: labelRect.minX + 4, y: labelRect.minY + 1),
            withAttributes: [.font: labelFont, .foregroundColor: pen]
        )

        guard let score = box.score else { return }
        let scoreText = Format.mark(score) as NSString
        let scoreFont = UIFont.systemFont(ofSize: max(rect.height * 0.42, 8), weight: .semibold)
        let scoreSize = scoreText.size(withAttributes: [.font: scoreFont])
        scoreText.draw(
            at: CGPoint(
                x: rect.midX - scoreSize.width / 2,
                y: rect.midY - scoreSize.height / 2
            ),
            withAttributes: [.font: scoreFont, .foregroundColor: pen]
        )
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

        // One file on disk per paper, then the archive is written from those
        // files. Holding every rendered PDF in memory and then building a
        // second full copy inside the zip is what killed the app on a class
        // of thirty.
        var files: [(name: String, url: URL)] = [(name: csvName, url: csvURL)]
        var exported: Set<UUID> = []
        for item in jobs {
            guard let pdfData = renderMarkedPDF(item.job) else { continue }
            let name = "\(item.studentName).pdf"
            let url = tempRoot.appendingPathComponent(
                name.replacingOccurrences(of: "/", with: "-")
            )
            try pdfData.write(to: url, options: .atomic)
            files.append((name: name, url: url))
            exported.insert(item.submissionID)
        }

        try ZipWriter.write(files: files, to: zipURL)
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
        let folderID = try await GoogleDriveService.shared.markedFolder(for: assignment)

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

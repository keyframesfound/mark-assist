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
        /// A merged one-mark run: the marks awarded across the run and how many
        /// questions it stands for. Both are nil on an ordinary box, and both
        /// stay nil on a merged run that is not fully confirmed — the PDF only
        /// ever prints approved marks.
        let mergedAwarded: Double?
        let mergedTotal: Double?

        init(
            rect: CGRect,
            label: String,
            score: Double?,
            mergedAwarded: Double? = nil,
            mergedTotal: Double? = nil
        ) {
            self.rect = rect
            self.label = label
            self.score = score
            self.mergedAwarded = mergedAwarded
            self.mergedTotal = mergedTotal
        }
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
                boxes: scoreBoxes(
                    for: page,
                    in: submission,
                    blocks: ocrBlocks(for: page, in: submission)
                ),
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

    /// The page's printed OCR lines, read from the same file the canvas reads.
    ///
    /// Left-margin placement is driven by where the printed text stops, so a
    /// box without these lines is a box the teacher never wrote in. The canvas
    /// gets them from `PageOCRStore`, an actor keyed on a `SubmissionPage`
    /// model; the snapshot pass is synchronous and off that path, so it reads
    /// the identical `ocr_page_<n>.json` the pipeline wrote beside the paper.
    ///
    /// A page imported before OCR was persisted has no file — the canvas
    /// recognises it lazily the first time it draws, and the export uses the
    /// ideal square until that page has been opened once.
    private static func ocrBlocks(
        for page: SubmissionPage,
        in submission: Submission
    ) -> [OCRTextBlock] {
        let directory = FileStorageManager.shared
            .resolve(submission.localPdfRelativePath)
            .deletingLastPathComponent()
        return LocalOCRService.shared
            .loadPage(directory: directory, pageIndex: page.pageIndex)?
            .blocks ?? []
    }

    /// The page's score boxes, placed exactly as the canvas places them.
    ///
    /// The teacher's boxes are a pure function of the answers' anchors, the
    /// page's printed lines, the margin and the box size, and crowded one-mark
    /// runs are merged into a single box. The canvas answers those questions
    /// from the page's OCR; the export used to answer them with no blocks and
    /// no merge, which is the "screen and export don't match" bug.
    private static func scoreBoxes(
        for page: SubmissionPage,
        in submission: Submission,
        blocks: [OCRTextBlock]
    ) -> [MarkedPDFJob.Box] {
        let onPage = submission.results.filter { $0.pageIndex == page.pageIndex }
        return scoreBoxesForExport(
            results: onPage,
            blocks: blocks,
            pageAspect: page.height / max(page.width, 1)
        )
    }

    /// The boxes a page exports, from the same inputs the canvas has. Pure and
    /// internal so the parity test can compare it with the canvas's sequence
    /// without a rendered PDF.
    static func scoreBoxesForExport(
        results: [QuestionResult],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat
    ) -> [MarkedPDFJob.Box] {
        guard !results.isEmpty else { return [] }
        let layout = MarkedPDFScoreBoxLayout.layout(
            results: results,
            blocks: blocks,
            pageAspect: pageAspect
        )
        let byRef = Dictionary(
            results.map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let groupsByID = Dictionary(
            layout.groups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return layout.boxes.map { box in
            if let group = groupsByID[box.questionRef] {
                let members = group.refs.compactMap { byRef[$0] }
                // A run only prints a number when every question in it is
                // confirmed; a partly decided run shows its range and nothing
                // else, so the PDF still carries no unapproved mark.
                let settled = members.count == group.refs.count
                    && members.allSatisfy { $0.state == .confirmed }
                return MarkedPDFJob.Box(
                    rect: box.rect,
                    label: group.id,
                    score: nil,
                    mergedAwarded: settled ? members.reduce(0) { $0 + $1.finalMark } : nil,
                    mergedTotal: settled ? Double(group.refs.count) : nil
                )
            }
            let result = byRef[box.questionRef]
            return MarkedPDFJob.Box(
                rect: box.rect,
                label: QuestionRef.display(box.questionRef),
                score: result?.state == .confirmed ? result?.finalMark : nil
            )
        }
    }

    /// Does the rasterising. Safe off the main thread: no SwiftData, no models.
    ///
    /// One page is decoded, drawn and released inside its own pool. The old
    /// version materialised every page of a paper before writing anything —
    /// a full-size base bitmap plus an overlay rendered at screen scale, both
    /// kept alive until the paper finished — so a class of thirty filled the
    /// heap with bitmaps and the app was jettisoned. A PDF is written page by
    /// page anyway; hold one.
    static func renderMarkedPDF(_ job: MarkedPDFJob) -> Data? {
        let bounds = PDFProcessingService.exportPageBounds
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        var wroteAPage = false

        let data = renderer.pdfData { context in
            for page in job.pages {
                let drew = autoreleasepool { () -> Bool in
                    guard let path = page.imagePath,
                          let base = PDFProcessingService.shared.loadPageImageForExport(relativePath: path)
                    else { return false }
                    let size = base.size
                    guard size.width > 0, size.height > 0 else { return false }

                    let scale = min(bounds.width / size.width, bounds.height / size.height)
                    let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
                    let origin = CGPoint(
                        x: (bounds.width - drawSize.width) / 2,
                        y: (bounds.height - drawSize.height) / 2
                    )

                    context.beginPage()
                    let cg = context.cgContext
                    cg.saveGState()
                    cg.translateBy(x: origin.x, y: origin.y)
                    cg.scaleBy(x: scale, y: scale)
                    // In page coordinates from here — the same ones the teacher
                    // marked in, so a score lands on the square they saw.
                    base.draw(in: CGRect(origin: .zero, size: size))
                    drawOverlay(
                        for: page,
                        pageSize: size,
                        total: job.total,
                        maxTotal: job.maxTotal,
                        totalField: job.totalField
                    )
                    cg.restoreGState()
                    return true
                }
                if drew { wroteAPage = true }
            }
        }

        return wroteAPage ? data : nil
    }

    /// Ink, score boxes and the total, drawn straight into the current
    /// page-transformed context.
    ///
    /// This used to be a raster renderer at the screen's scale. On a 3x iPad
    /// that is a ~130 MB bitmap for a single A4 page, held alongside the page
    /// it was about to be composited onto.
    private static func drawOverlay(
        for page: MarkedPDFJob.Page,
        pageSize: CGSize,
        total: Double,
        maxTotal: Double,
        totalField: CGRect?
    ) {
        if let drawingData = page.drawingData, let drawing = try? PKDrawing(data: drawingData) {
            let image = drawing.image(from: CGRect(origin: .zero, size: pageSize), scale: 1.0)
            image.draw(at: .zero)
        }

        // Each decided mark, printed in the score box the teacher saw — the
        // label on the box's top-left corner, the score in its middle. No tick
        // and no in-text mark: the box carries the result.
        for box in page.boxes {
            draw(box, pageSize: pageSize)
        }

        // The total, in the paper's own field when it prints one and in the
        // top-right whitespace when it does not. PaperTotal decides the rect,
        // and the canvas draws the same number in the same spot.
        if page.isTitlePage {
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

        let merged = box.mergedAwarded != nil && box.mergedTotal != nil
        // The same dashed square the teacher sees on screen: a merged run uses
        // MergedScoreBoxGuide's slightly rounder corner.
        let path = UIBezierPath(roundedRect: rect, cornerRadius: merged ? 8 : 7)
        pen.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()

        // The question label, inside the box's top-left corner — the ref range
        // for a merged run, exactly as the guide prints it.
        let labelFont = UIFont.systemFont(ofSize: max(min(rect.height * 0.27, 16), 10), weight: .bold)
        let label = box.label as NSString
        label.draw(
            at: CGPoint(x: rect.minX + 2, y: rect.minY + 2),
            withAttributes: [.font: labelFont, .foregroundColor: pen]
        )

        if let awarded = box.mergedAwarded, let total = box.mergedTotal {
            // A merged run fills its box with "4/4", the same reading the
            // canvas gives it: range top-left, total in the middle.
            let fraction = "(\(Format.mark(awarded)))/\(Format.mark(total))" as NSString
            let font = UIFont.systemFont(ofSize: max(min(rect.height * 0.27, 16), 10), weight: .heavy)
            let size = fraction.size(withAttributes: [.font: font])
            fraction.draw(
                at: CGPoint(
                    x: rect.midX - size.width / 2,
                    y: rect.midY - size.height / 2 + font.pointSize * 0.3
                ),
                withAttributes: [.font: font, .foregroundColor: pen]
            )
            return
        }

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

    /// -logExportMemory on the launch arguments prints the resident size after
    /// every paper, so a class-sized export can be watched on a device. Silent
    /// otherwise.
    private static func logFootprintIfRequested(paper: Int, of total: Int) {
        guard ProcessInfo.processInfo.arguments.contains("-logExportMemory") else { return }
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        NSLog(
            "EXPORT paper %d/%d footprint %d MB",
            paper,
            total,
            Int(info.resident_size / 1_048_576)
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
    static func exportAll(
        for assignment: Assignment,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> (csvURL: URL, zipURL: URL, pdfCount: Int) {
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
                jobs: jobs,
                progress: progress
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
        jobs: [BundleJob],
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> BundleOutcome {
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        try csvData.write(to: csvURL, options: .atomic)

        // One file on disk per paper, then the archive is written from those
        // files. Holding every rendered PDF in memory and then building a
        // second full copy inside the zip is what killed the app on a class
        // of thirty.
        var files: [(name: String, url: URL)] = [(name: csvName, url: csvURL)]
        var exported: Set<UUID> = []
        let total = jobs.count
        for (index, item) in jobs.enumerated() {
            // One paper's bitmaps live and die inside this pool. renderMarkedPDF
            // has its own per-page pool, but the PDF data and path strings it
            // brings back would otherwise accumulate for the whole class.
            try autoreleasepool {
                guard let pdfData = renderMarkedPDF(item.job) else { return }
                let name = "\(item.studentName).pdf"
                let url = tempRoot.appendingPathComponent(
                    name.replacingOccurrences(of: "/", with: "-")
                )
                try pdfData.write(to: url, options: .atomic)
                files.append((name: name, url: url))
                exported.insert(item.submissionID)
            }
            progress?(index + 1, total)
            logFootprintIfRequested(paper: index + 1, of: total)
        }

        try ZipWriter.write(files: files, to: zipURL)
        return BundleOutcome(pdfCount: exported.count, exportedIDs: exported)
    }
}

/// The canvas's score-box geometry, in one place, so the export cannot drift
/// away from it again.
///
/// PageCompositeView derives a page's boxes in three steps: size the square
/// from the page's printed lines, place one provisional box per result, then
/// merge crowded one-mark runs and re-place the survivors with each merged run
/// taking one row (PageCompositeView.swift:87-97). The export asked the same
/// ScoreBox questions but with no OCR blocks and no merge, so a page with a
/// busy right margin drew bigger boxes — and one box per result — in the PDF
/// than on screen. This is that same sequence driven by plain inputs, so the
/// snapshot pass can run it and a test can compare it with the canvas's calls.
///
/// The canvas's merge also receives pageRegions indirectly through its note
/// placement, but regions never move a score box: scoreBoxes reads only the
/// OCR lines, the anchors and the page aspect. Export therefore needs nothing
/// from PageRegionStore, and uses the same defaults the canvas uses when
/// detection has not landed.
enum MarkedPDFScoreBoxLayout {
    struct Layout {
        let boxes: [ScoreBox]
        let groups: [ScoreBoxGroup]
    }

    static func layout(
        results: [QuestionResult],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat
    ) -> Layout {
        // Provisional: one box per result, sized from the margin the printed
        // lines leave free.
        let provisional = place(
            results: results,
            groups: [],
            blocks: blocks,
            pageAspect: pageAspect
        )
        let groups = ScoreBoxMerge.groups(
            results: results,
            boxes: provisional,
            sectionHeadingYs: sectionHeadingYs(blocks)
        )
        let merged = Set(groups.flatMap(\.refs))
        // A merged run is one row of the column, at the first question it
        // covers; its members no longer reserve rows of their own.
        let boxes = place(
            results: results.filter { !merged.contains($0.questionRef) },
            groups: groups,
            blocks: blocks,
            pageAspect: pageAspect
        )
        return Layout(boxes: boxes, groups: groups)
    }

    /// Mirrors PageCompositeView.scoreBoxes(for:plus:). Always the right
    /// margin: the canvas never moves a box to the left because the print runs
    /// wide, it shrinks the square instead.
    private static func place(
        results: [QuestionResult],
        groups: [ScoreBoxGroup],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat
    ) -> [ScoreBox] {
        let size = ScoreBox.sizeForMargin(
            blocks: blocks,
            margin: .right,
            pageAspect: pageAspect
        )
        var entries = results.map { ($0.questionRef, $0.anchorY) }
        entries += groups.map { ($0.id, $0.anchorY) }
        return ScoreBox.placements(
            for: entries,
            margin: .right,
            size: size,
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
    }

    /// Mirrors PageCompositeView.sectionHeadingYs: a run never merges across a
    /// printed "Section"/"Part" heading.
    private static func sectionHeadingYs(_ blocks: [OCRTextBlock]) -> [Double] {
        blocks
            .filter {
                let text = $0.text.lowercased().trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("section") || text.hasPrefix("part")
            }
            .map(\.y)
    }
}

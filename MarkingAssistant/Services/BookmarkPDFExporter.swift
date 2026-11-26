import Foundation
import UIKit

/// One PDF of every bookmark in an assignment: the crop the teacher flagged,
/// the student and page it came from, and the note they wrote. Built for
/// revision — the teacher reads it away from the app, so the crop has to be a
/// picture in the file, not a rectangle pointing at a page.
///
/// The job is plain values (paths and strings), so the PDF can be drawn off the
/// main actor while the models stay untouched. Crop bitmaps live in a temp
/// directory shared by the job and the renderer, and both ends clean up their
/// own half: the renderer after it has drawn the images, export(for:) even when
/// the render never happened.
enum BookmarkPDFExporter {
    /// Everything one bookmarks PDF needs, copied out of SwiftData.
    struct BookmarkPDFJob: Sendable {
        struct Row: Sendable {
            let studentName: String
            let pageIndex: Int
            let note: String
            /// On-disk JPEG of the crop, nil when the crop could not be
            /// rendered. The renderer draws a placeholder rather than dropping
            /// the row — a bookmark with no picture is still worth reading.
            let imagePath: String?
        }

        let assignmentTitle: String
        let generatedAt: Date
        let rows: [Row]
        /// The per-export directory holding the row JPEGs, when the job owns
        /// one. Hand-built jobs (tests) leave it nil and the renderer only
        /// removes the files each row points at.
        let tempDirectory: URL?

        init(
            assignmentTitle: String,
            generatedAt: Date,
            rows: [Row],
            tempDirectory: URL? = nil
        ) {
            self.assignmentTitle = assignmentTitle
            self.generatedAt = generatedAt
            self.rows = rows
            self.tempDirectory = tempDirectory
        }
    }

    // MARK: Job

    /// Snapshots every bookmark and renders its crop to a temp JPEG.
    ///
    /// Main-actor because SwiftData relationships are only safe to walk here.
    /// Rows are ordered the way the PDF reads: student, then page, then the
    /// order the bookmarks were made.
    @MainActor
    static func makeJob(for assignment: Assignment) async -> BookmarkPDFJob? {
        let bookmarks = assignment.submissions.flatMap { submission in
            submission.bookmarks.map { (submission, $0) }
        }
        guard !bookmarks.isEmpty else { return nil }

        let ordered = bookmarks.sorted { lhs, rhs in
            let nameOrder = lhs.0.studentName.compare(
                rhs.0.studentName,
                options: .caseInsensitive,
                locale: nil
            )
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            if lhs.1.pageIndex != rhs.1.pageIndex { return lhs.1.pageIndex < rhs.1.pageIndex }
            if lhs.1.createdAt != rhs.1.createdAt { return lhs.1.createdAt < rhs.1.createdAt }
            // Two bookmarks made in the same instant should not swap between
            // exports, so the tie is broken by identity.
            return lhs.1.id.uuidString < rhs.1.id.uuidString
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Bookmarks-\(String(assignment.id.uuidString.prefix(8)))-\(Int(Date().timeIntervalSince1970))",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var rows: [BookmarkPDFJob.Row] = []
        rows.reserveCapacity(ordered.count)
        for (submission, bookmark) in ordered {
            var imagePath: String?
            if let page = submission.pages.first(where: { $0.pageIndex == bookmark.pageIndex }),
               let image = await BookmarkCropRenderer.shared.image(
                   for: page,
                   rect: bookmark.rect,
                   maxPixelSize: 900
               ),
               let jpeg = image.jpegData(compressionQuality: 0.8) {
                let url = directory.appendingPathComponent("\(bookmark.id.uuidString).jpg")
                if (try? jpeg.write(to: url, options: .atomic)) != nil {
                    imagePath = url.path
                }
            }
            rows.append(
                BookmarkPDFJob.Row(
                    studentName: submission.studentName,
                    pageIndex: bookmark.pageIndex,
                    note: bookmark.note,
                    imagePath: imagePath
                )
            )
        }

        return BookmarkPDFJob(
            assignmentTitle: assignment.title,
            generatedAt: Date(),
            rows: rows,
            tempDirectory: directory
        )
    }

    // MARK: Render

    /// Draws the job. Pure: no models, no storage beyond reading the row
    /// JPEGs, so it is safe on a background task.
    ///
    /// Cards are two columns across, broken to a new page when the next row
    /// would not fit — a card is never split across pages.
    static func render(_ job: BookmarkPDFJob) -> Data? {
        guard !job.rows.isEmpty else { return nil }
        // The row JPEGs exist only for this render. Delete them however the
        // draw ends: the exporter's temp directory would otherwise grow by a
        // few hundred KB on every bookmark change.
        defer { cleanUp(job) }

        let bounds = PDFProcessingService.exportPageBounds
        let perPage = Layout.columns * Layout.rowsPerPage
        let pageCount = Int(ceil(Double(job.rows.count) / Double(perPage)))
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)

        let data = renderer.pdfData { context in
            for page in 0..<pageCount {
                context.beginPage()
                // One page's bitmaps live and die with the pool, matching the
                // marked-paper renderer.
                autoreleasepool {
                    drawHeader(
                        title: job.assignmentTitle,
                        bounds: bounds
                    )
                    drawFooter(page: page + 1, of: pageCount, bounds: bounds)

                    let start = page * perPage
                    let end = min(start + perPage, job.rows.count)
                    for index in start..<end {
                        let slot = index - start
                        let column = slot % Layout.columns
                        let row = slot / Layout.columns
                        let origin = CGPoint(
                            x: Layout.margin + CGFloat(column) * (Layout.cardWidth + Layout.columnGap),
                            y: Layout.contentTop + CGFloat(row) * (Layout.cardHeight + Layout.rowGap)
                        )
                        draw(job.rows[index], at: origin)
                    }
                }
            }
        }

        return data
    }

    /// Job + render + guaranteed cleanup, for callers that just want bytes.
    ///
    /// Rendering happens on a detached task: a class's worth of crops is
    /// hundreds of milliseconds of image and text drawing, and the sync that
    /// asks for this runs from the canvas.
    @MainActor
    static func export(for assignment: Assignment) async -> Data? {
        guard let job = await makeJob(for: assignment) else { return nil }
        defer { removeTempDirectory(job.tempDirectory) }
        return await Task.detached(priority: .utility) { render(job) }.value
    }

    /// The name the file always has in Marked/, so an upload replaces the
    /// previous one instead of adding a second. Same shape as the scores CSV,
    /// with the separators Drive treats as path syntax removed.
    static func fileName(for assignment: Assignment) -> String {
        // Allowlist rather than blocklist: Drive's query layer and the Files
        // app both object to \ / ? * and control characters, and a school
        // title is arbitrary text.
        let allowed = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: " -_()")
        )
        let cleaned = assignment.title.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let safe = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(safe.isEmpty ? "Assignment" : safe)_bookmarks.pdf"
    }

    // MARK: Drawing

    private enum Layout {
        static let margin: CGFloat = 40
        static let cardWidth: CGFloat = 240
        static let imageHeight: CGFloat = 150
        /// Crop frame + name + page + three note lines + breathing room.
        static let cardHeight: CGFloat = 236
        static let columns = 2
        /// 595 − 80 margins − 480 cards leaves 35 to separate the columns.
        static let columnGap: CGFloat = 35
        static let rowGap: CGFloat = 18
        static let contentTop: CGFloat = 100
        /// 842 − top − footer, divided by one card plus its gap.
        static let rowsPerPage = 2
    }

    // The bookmark navy, matching MABookmark.ink (#13295D). Kept as a literal
    // because this renderer must not touch SwiftUI colour values off the main
    // actor.
    private static let ink = UIColor(red: 0x13 / 255, green: 0x29 / 255, blue: 0x5D / 255, alpha: 1)
    private static let secondary = UIColor(red: 0x55 / 255, green: 0x5F / 255, blue: 0x6F / 255, alpha: 1)
    private static let placeholderFill = UIColor(white: 0.96, alpha: 1)

    private static func drawHeader(title: String, bounds: CGRect) {
        let heading = NSAttributedString(
            string: "Bookmarks",
            attributes: [
                .font: UIFont.systemFont(ofSize: 20, weight: .bold),
                .foregroundColor: UIColor(red: 0x12 / 255, green: 0x1C / 255, blue: 0x2A / 255, alpha: 1),
            ]
        )
        heading.draw(at: CGPoint(x: Layout.margin, y: 32))

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let subtitle = NSAttributedString(
            string: title,
            attributes: [
                .font: UIFont.systemFont(ofSize: 11),
                .foregroundColor: secondary,
                .paragraphStyle: style,
            ]
        )
        subtitle.draw(
            in: CGRect(x: Layout.margin, y: 58, width: bounds.width - 2 * Layout.margin, height: 15)
        )
    }

    private static func drawFooter(page: Int, of pages: Int, bounds: CGRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSAttributedString(
            string: "Page \(page) of \(pages)",
            attributes: [
                .font: UIFont.systemFont(ofSize: 9),
                .foregroundColor: secondary,
                .paragraphStyle: style,
            ]
        )
        text.draw(
            in: CGRect(
                x: Layout.margin,
                y: bounds.height - 32,
                width: bounds.width - 2 * Layout.margin,
                height: 12
            )
        )
    }

    private static func draw(_ row: BookmarkPDFJob.Row, at origin: CGPoint) {
        let imageFrame = CGRect(
            x: origin.x,
            y: origin.y,
            width: Layout.cardWidth,
            height: Layout.imageHeight
        )
        drawCrop(row.imagePath, in: imageFrame)

        let name = NSAttributedString(
            string: row.studentName,
            attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: UIColor(red: 0x12 / 255, green: 0x1C / 255, blue: 0x2A / 255, alpha: 1),
            ]
        )
        name.draw(
            in: CGRect(x: origin.x, y: imageFrame.maxY + 8, width: Layout.cardWidth, height: 16)
        )

        let pageLabel = NSAttributedString(
            string: "Page \(row.pageIndex + 1)",
            attributes: [
                .font: UIFont.systemFont(ofSize: 10),
                .foregroundColor: secondary,
            ]
        )
        pageLabel.draw(
            in: CGRect(x: origin.x, y: imageFrame.maxY + 25, width: Layout.cardWidth, height: 13)
        )

        let noteStyle = NSMutableParagraphStyle()
        noteStyle.lineBreakMode = .byTruncatingTail
        noteStyle.maximumLineHeight = 12
        let trimmed = row.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNote = !trimmed.isEmpty
        let note = NSAttributedString(
            string: hasNote ? trimmed : "No note",
            attributes: [
                .font: UIFont.systemFont(ofSize: 10),
                .foregroundColor: hasNote ? secondary : secondary.withAlphaComponent(0.7),
                .paragraphStyle: noteStyle,
            ]
        )
        note.draw(
            in: CGRect(x: origin.x, y: imageFrame.maxY + 42, width: Layout.cardWidth, height: 36)
        )
    }

    /// The crop, aspect-fit inside its frame, or a quiet placeholder when the
    /// render returned nothing. The dashed navy frame is the same bookmark
    /// language the canvas uses, so a printed card is recognisable as one.
    private static func drawCrop(_ path: String?, in frame: CGRect) {
        if let path, let image = UIImage(contentsOfFile: path), image.size.width > 0, image.size.height > 0 {
            let scale = min(frame.width / image.size.width, frame.height / image.size.height)
            let size = CGSize(
                width: image.size.width * scale,
                height: image.size.height * scale
            )
            let target = CGRect(
                x: frame.midX - size.width / 2,
                y: frame.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            UIGraphicsGetCurrentContext()?.saveGState()
            UIBezierPath(roundedRect: frame, cornerRadius: 6).addClip()
            image.draw(in: target)
            UIGraphicsGetCurrentContext()?.restoreGState()
        } else {
            placeholderFill.setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: 6).fill()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let text = NSAttributedString(
                string: "Crop unavailable",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 9),
                    .foregroundColor: secondary,
                    .paragraphStyle: style,
                ]
            )
            text.draw(
                in: CGRect(x: frame.minX, y: frame.midY - 7, width: frame.width, height: 14)
            )
        }

        let border = UIBezierPath(roundedRect: frame, cornerRadius: 6)
        ink.withAlphaComponent(0.5).setStroke()
        border.lineWidth = 1
        border.setLineDash([5, 3], count: 2, phase: 0)
        border.stroke()
    }

    // MARK: Cleanup

    /// Best-effort: a failed delete of a temp file is not worth a log line,
    /// but the directory has to go or each bookmark edit leaves images behind.
    private static func cleanUp(_ job: BookmarkPDFJob) {
        var directories = Set<URL>()
        for row in job.rows {
            guard let path = row.imagePath else { continue }
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.removeItem(at: url)
            directories.insert(url.deletingLastPathComponent())
        }
        if let tempDirectory = job.tempDirectory {
            directories.insert(tempDirectory)
        }
        // Only the exporter's own directories. A caller-supplied path that
        // happens to share a parent must not be able to widen the delete.
        for directory in directories where directory.lastPathComponent.hasPrefix("Bookmarks-") {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func removeTempDirectory(_ directory: URL?) {
        guard let directory, directory.lastPathComponent.hasPrefix("Bookmarks-") else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

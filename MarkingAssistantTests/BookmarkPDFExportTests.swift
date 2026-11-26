import PDFKit
import UIKit
import XCTest
@testable import MarkingAssistant

/// The bookmarks PDF is read outside the app, so the few things a reader
/// depends on are pinned here: an A4 page, real page breaks once the cards run
/// past one sheet, the same replace-in-place file name each sync uses, and a
/// card that survives a crop the renderer could not produce.
final class BookmarkPDFExportTests: XCTestCase {
    private var folder: String!

    override func setUpWithError() throws {
        folder = "Tests/Bookmarks-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: FileStorageManager.shared.resolve(folder))
    }

    /// Writes a solid-colour JPEG the way the exporter writes its crops, and
    /// returns the absolute path the row stores.
    private func crop(named name: String, color: UIColor) throws -> String {
        let size = CGSize(width: 320, height: 200)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        let relative = "\(folder!)/\(name).jpg"
        try FileStorageManager.shared.write(data, toRelative: relative)
        return FileStorageManager.shared.resolve(relative).path
    }

    private func makeJob(_ rows: [BookmarkPDFExporter.BookmarkPDFJob.Row]) -> BookmarkPDFExporter.BookmarkPDFJob {
        BookmarkPDFExporter.BookmarkPDFJob(
            assignmentTitle: "Unit 3 / Mock: Part A",
            generatedAt: Date(),
            rows: rows
        )
    }

    func testTwoRowsRenderOneA4Page() throws {
        let pdfJob = makeJob([
            .init(
                studentName: "Chan Tai Man",
                pageIndex: 0,
                note: "Good use of evidence.",
                imagePath: try crop(named: "chan", color: .systemBlue)
            ),
            .init(
                studentName: "Wong Siu Mei",
                pageIndex: 2,
                note: "",
                imagePath: try crop(named: "wong", color: .systemGreen)
            ),
        ])

        let data = try XCTUnwrap(BookmarkPDFExporter.render(pdfJob))
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThanOrEqual(document.pageCount, 1)

        let bounds = try XCTUnwrap(document.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertEqual(bounds.width, 595, accuracy: 1)
        XCTAssertEqual(bounds.height, 842, accuracy: 1)
    }

    func testNoRowsProducesNoDocument() {
        XCTAssertNil(BookmarkPDFExporter.render(makeJob([])))
    }

    func testTwelveRowsBreakAcrossPages() throws {
        let rows = (0..<12).map { index in
            BookmarkPDFExporter.BookmarkPDFJob.Row(
                studentName: "Student \(index + 1)",
                pageIndex: index % 3,
                note: "Note \(index)",
                imagePath: nil
            )
        }
        let data = try XCTUnwrap(BookmarkPDFExporter.render(makeJob(rows)))
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThan(document.pageCount, 1)
    }

    func testFileNameReplacesPathSeparators() {
        let assignment = Assignment(title: "Unit 3 / Mock: Part A", maxTotal: 10)
        let name = BookmarkPDFExporter.fileName(for: assignment)
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(":"))
        XCTAssertTrue(name.hasSuffix("_bookmarks.pdf"))
        XCTAssertEqual(name, "Unit 3 - Mock- Part A_bookmarks.pdf")
    }

    func testMissingCropStillRendersACard() throws {
        let pdfJob = makeJob([
            .init(
                studentName: "Lee Ka Yan",
                pageIndex: 1,
                note: "Crop failed on import — the note still matters.",
                imagePath: nil
            ),
        ])
        let data = try XCTUnwrap(BookmarkPDFExporter.render(pdfJob))
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 1)
    }
}

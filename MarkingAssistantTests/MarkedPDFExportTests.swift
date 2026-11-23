import PencilKit
import PDFKit
import UIKit
import XCTest
@testable import MarkingAssistant

/// The marked-PDF renderer walks a whole class, so its cheap properties are
/// worth pinning: one output page per paper page, the shared A4 page, and no
/// document at all when the pages are gone. The crash this replaced came from
/// materialising every page at once; the page-by-page path has to keep the
/// same output while holding one page at a time.
final class MarkedPDFExportTests: XCTestCase {
    private var folder: String!

    override func setUpWithError() throws {
        folder = "Tests/Export-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: FileStorageManager.shared.resolve(folder))
    }

    /// Writes a plain page image and returns the relative path the job stores.
    private func page(named name: String, gray: CGFloat) throws -> String {
        let size = CGSize(width: 400, height: 566)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor(white: gray, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = try XCTUnwrap(image.pngData())
        let relative = "\(folder!)/\(name).png"
        try FileStorageManager.shared.write(data, toRelative: relative)
        return relative
    }

    func testWritesOnePagePerPaperPageOnA4() throws {
        let job = MarkedPDFJob(
            pages: [
                .init(
                    imagePath: try page(named: "p0", gray: 1.0),
                    drawingData: PKDrawing().dataRepresentation(),
                    results: [],
                    boxes: [
                        .init(
                            rect: CGRect(x: 0.70, y: 0.20, width: 0.20, height: 0.08),
                            label: "1(a)",
                            score: 2
                        )
                    ],
                    isTitlePage: true
                ),
                .init(
                    imagePath: try page(named: "p1", gray: 0.9),
                    drawingData: nil,
                    results: [],
                    boxes: [],
                    isTitlePage: false
                ),
                .init(
                    imagePath: try page(named: "p2", gray: 0.8),
                    drawingData: nil,
                    results: [],
                    boxes: [],
                    isTitlePage: false
                ),
            ],
            total: 5,
            maxTotal: 8,
            totalField: nil
        )

        let data = try XCTUnwrap(ExportService.renderMarkedPDF(job))
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 3, "Every page that loads must reach the PDF")

        let bounds = try XCTUnwrap(document.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertEqual(bounds.width, 595, accuracy: 1)
        XCTAssertEqual(bounds.height, 842, accuracy: 1)
    }

    func testAMissingPageProducesNoDocument() {
        let job = MarkedPDFJob(
            pages: [
                .init(
                    imagePath: "Tests/never-written.png",
                    drawingData: nil,
                    results: [],
                    boxes: [],
                    isTitlePage: false
                )
            ],
            total: 0,
            maxTotal: 0,
            totalField: nil
        )
        XCTAssertNil(ExportService.renderMarkedPDF(job))
    }
}

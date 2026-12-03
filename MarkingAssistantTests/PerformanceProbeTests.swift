import UIKit
import XCTest
@testable import MarkingAssistant

/// Main-thread cost probes for the hot paths that run inside `body`, per
/// scroll tick, or per touch sample. They print machine-greppable lines:
///
///     PERF|<label>|<microseconds per iteration>|µs|iterations
///
/// so a before/after run can be diffed instead of eyeballed. These are not
/// correctness tests — they exist to prove a performance claim with a number
/// rather than a hunch.
final class PerformanceProbeTests: XCTestCase {

    // MARK: Harness

    @MainActor
    func testThumbnailRequestDoesNotReplaceFullPageInCache() async throws {
        let relativePath = "page-cache-\(UUID().uuidString).jpg"
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 640), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 640))
        }
        let service = PDFProcessingService.shared
        try service.saveJPEG(image, toRelative: relativePath)
        defer { try? FileManager.default.removeItem(at: FileStorageManager.shared.resolve(relativePath)) }

        let thumbnail = await service.pageImage(relativePath: relativePath, maxPixelSize: 200)
        let fullPage = await service.pageImage(relativePath: relativePath, maxPixelSize: PDFProcessingService.storedLongEdge)
        XCTAssertEqual(thumbnail?.cgImage?.height, 200)
        XCTAssertEqual(fullPage?.cgImage?.height, 640)
    }

    private func probe(_ label: String, iterations: Int = 200, _ body: () -> Void) {
        for _ in 0..<5 { body() }
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations { body() }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let perIteration = elapsed / Double(iterations) * 1_000_000
        print(String(format: "PERF|%@|%.1f|us|%d", label, perIteration, iterations))
    }

    /// 60 printed lines on one page — a typical worksheet.
    private func pageBlocks(count: Int = 60) -> [OCRTextBlock] {
        (0..<count).map { index in
            OCRTextBlock(
                text: "line \(index)",
                x: 0.09,
                y: 0.04 + Double(index) * 0.015,
                width: 0.72,
                height: 0.012
            )
        }
    }

    private func questionSpecs(_ assignment: Assignment, refs: [String]) {
        assignment.questionSpecs = refs.enumerated().map { index, ref in
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: ref,
                blankPageIndex: 0,
                anchorX: 0.5,
                anchorY: 0.1 + Double(index) * 0.1,
                questionText: "Question \(ref)",
                markingCriteria: "",
                modelAnswer: "",
                maxMark: 3
            )
            spec.assignment = assignment
            return spec
        }
    }

    private func seededCrops() -> [QuestionCrop] {
        (0..<8).map { index in
            QuestionCrop(
                questionRefs: ["\(index + 1)(a)"],
                segments: [
                    CropSegment(pageIndex: index / 3, x: 0.05, y: 0.06, width: 0.9, height: 0.22),
                    CropSegment(pageIndex: index / 3, x: 0.05, y: 0.29, width: 0.9, height: 0.05),
                ],
                sortOrder: index
            )
        }
    }

    // MARK: Assignment.crops — three JSON decodes per boolean

    func testProbeCropsGetterDecode() {
        let assignment = Assignment(title: "Probe", maxTotal: 40)
        assignment.crops = seededCrops()
        probe("Assignment.crops-getter") { _ = assignment.crops.count }
    }

    func testProbeHasCompleteCropLayout() {
        let assignment = Assignment(title: "Probe", maxTotal: 40)
        questionSpecs(assignment, refs: (0..<8).map { "\($0 + 1)(a)" })
        assignment.crops = seededCrops()
        XCTAssertTrue(assignment.hasCompleteCropLayout)
        probe("Assignment.hasCompleteCropLayout") { _ = assignment.hasCompleteCropLayout }
    }

    func testProbeUsesCropFeed() {
        let assignment = Assignment(title: "Probe", maxTotal: 40)
        questionSpecs(assignment, refs: (0..<8).map { "\($0 + 1)(a)" })
        assignment.crops = seededCrops()
        assignment.markingMode = .perQuestion
        probe("Assignment.usesCropFeed") { _ = assignment.usesCropFeed }
    }

    func testProbeProfileReferenceFiles() {
        let profile = MarkingProfile(name: "Probe")
        profile.referenceFiles = (0..<4).map { index in
            ProfileReferenceFile(
                id: UUID(),
                name: "scheme-\(index).pdf",
                relativePath: "ProfileReferences/x/\(index).pdf",
                addedAt: Date()
            )
        }
        probe("MarkingProfile.referenceFiles-getter") { _ = profile.referenceFiles.count }
    }

    // MARK: PageCompositeView.scoreBoxes — recomputed on every body read

    func testProbeScoreBoxLayoutForOnePageBodyPass() {
        let blocks = pageBlocks()
        let pageAspect: CGFloat = 1.4142
        let marks: [(questionRef: String, anchorY: Double)] = (0..<10).map {
            ("\($0 + 1)(a)", 0.06 + Double($0) * 0.09)
        }

        // One access, exactly as `PageCompositeView.scoreBoxes` computes it.
        probe("ScoreBoxLayout.single-access") {
            let margin = ScoreBox.preferredMargin(blocks: blocks, pageAspect: pageAspect)
            let size = ScoreBox.sizeForMargin(blocks: blocks, margin: margin, pageAspect: pageAspect)
            _ = ScoreBox.placements(for: marks, margin: margin, size: size)
        }

        // What one `body` pass used to cost: the view read `scoreBoxes` at
        // ~11 sites (ForEach arrays, tap targets, scribble boxes, badges).
        probe("ScoreBoxLayout.body-pass-unhoisted-11x", iterations: 100) {
            for _ in 0..<11 {
                let margin = ScoreBox.preferredMargin(blocks: blocks, pageAspect: pageAspect)
                let size = ScoreBox.sizeForMargin(blocks: blocks, margin: margin, pageAspect: pageAspect)
                _ = ScoreBox.placements(for: marks, margin: margin, size: size)
            }
        }

        // What it costs now: hoisted into one `let` per pass.
        probe("ScoreBoxLayout.body-pass-hoisted-1x", iterations: 100) {
            let margin = ScoreBox.preferredMargin(blocks: blocks, pageAspect: pageAspect)
            let size = ScoreBox.sizeForMargin(blocks: blocks, margin: margin, pageAspect: pageAspect)
            _ = ScoreBox.placements(for: marks, margin: margin, size: size)
        }

        // And the linear scan `pageResults.first { $0.questionRef == … }`
        // repeated per box, twice, in the same body.
        let refs = marks.map(\.questionRef)
        probe("ResultLookup.linear-scan-22x") {
            for _ in 0..<22 {
                for ref in refs where ref == "5(a)" { break }
            }
        }
    }

    // MARK: Page image decode — the cold path behind every scroll miss

    func testProbePageImageDecode() throws {
        let image = Self.rasterizedTestPage(longEdge: 1600)
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.85))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-probe-page.jpg")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        // `UIImage(contentsOfFile:)` is lazy — the JPEG is not decoded until
        // it is drawn, so measuring the init alone understates the stall.
        probe("PageImage.lazyInit-1600px", iterations: 30) {
            _ = UIImage(contentsOfFile: url.path)
        }

        // What the frame actually pays when the page first draws: decode the
        // whole 1600 px JPEG to RGBA (≈ 1131 × 1600 × 4 ≈ 7 MB).
        probe("PageImage.forceDecode-1600px", iterations: 30) {
            guard let image = UIImage(contentsOfFile: url.path) else { return }
            _ = image.cgImage?.dataProvider?.data
        }

        // And what SwiftUI pays to put it on screen at page size.
        let drawSize = CGSize(width: 520, height: 735)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        probe("PageImage.decodeAndDrawAtPageSize", iterations: 20) {
            guard let image = UIImage(contentsOfFile: url.path) else { return }
            UIGraphicsImageRenderer(size: drawSize, format: format).image { context in
                image.draw(in: CGRect(origin: .zero, size: drawSize))
                _ = context
            }
        }

        // What a grid thumbnail should cost: decode straight to display size.
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        probe("PageImage.thumbnailDecode-300px", iterations: 30) {
            _ = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 300,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary
            )
        }
    }

    // MARK: Page stack signature — rebuilt as a string per update

    func testProbeContentSignature() {
        let pageIDs = (0..<12).map { _ in UUID().uuidString }
        let resultIDs = (0..<120).map { _ in UUID().uuidString }
        let bookmarkIDs = (0..<24).map { _ in UUID().uuidString }
        probe("PageStack.contentSignature") {
            let pages = pageIDs.joined(separator: ",")
            let results = resultIDs.joined(separator: ",")
            let bookmarks = bookmarkIDs.joined(separator: ",")
            _ = "\(pages)|\(results)|\(bookmarks)"
        }
    }

    // MARK: Disk and IO on the main thread

    func testProbeImportLogLineWrite() {
        // A log line currently opens/seeks/writes a FileHandle per call, from
        // main-actor import code.
        probe("ImportLog.write-line", iterations: 100) {
            ImportLog.write("PERF probe line — import stage progress")
        }
    }

    func testProbeTotalSizeBytes() throws {
        // Settings enumerates and stats the whole Assignments tree on the main
        // actor. Build a realistic tree, then measure one pass.
        let manager = FileStorageManager.shared
        let assignment = UUID()
        let directory = manager.assignmentDirectory(assignment)
        defer { manager.removeAssignment(assignment) }
        for student in 0..<30 {
            let folder = directory.appendingPathComponent("s\(student)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for page in 0..<4 {
                let data = Data(repeating: 0x41, count: 4096)
                try data.write(to: folder.appendingPathComponent("page_\(page).jpg"))
            }
        }
        probe("FileStorageManager.totalSizeBytes-120files", iterations: 20) {
            _ = manager.totalSizeBytes()
        }
        // The caller-side cost of `totalSizeBytesAsync()` is a suspension, not a
        // measured interval: SettingsView awaits it from a `.task`, so the main
        // actor is free while the detached walk runs. Timing it from a blocking
        // test thread would measure the walk again and misreport it as a stall.
    }

    func testProbeImportDownscale() {
        // Import rasterises at 2400 px for OCR, then downscales to 1600 for
        // storage — a second full-size render per page.
        let large = Self.rasterizedTestPage(longEdge: 2400)
        probe("PDFProcessing.downscale-2400to1600", iterations: 20) {
            _ = PDFProcessingService.shared.downscaled(large, longEdge: 1600)
        }
    }

    // MARK: Helpers

    /// A synthetic page at the stored resolution — printed-looking content so
    /// the JPEG entropy (and therefore the decode cost) is realistic.
    private static func rasterizedTestPage(longEdge: CGFloat) -> UIImage {
        let size = CGSize(width: longEdge / 1.4142, height: longEdge)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for line in 0..<40 {
                let y = 40 + CGFloat(line) * 36
                UIColor.black.withAlphaComponent(0.82).setFill()
                context.fill(CGRect(x: 60, y: y, width: size.width - 200, height: 9))
                context.fill(CGRect(x: 60, y: y + 14, width: (size.width - 200) * 0.72, height: 9))
            }
        }
    }
}

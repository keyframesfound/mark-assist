import UIKit
import XCTest
@testable import MarkingAssistant

/// Grounding's first step decides what counts as "the student wrote this", and
/// every block downstream inherits that decision. The subtraction is tested as
/// plain arithmetic on tiny buffers — a pen stroke is nine pixels here, not a
/// photograph — and the end-to-end builder is checked only for the properties
/// the rest of the pipeline relies on: the grid's shape, the template path
/// cancelling the printed page, and determinism.
final class InkMaskBuilderTests: XCTestCase {
    // MARK: - subtract(template:student:)

    func testSubtractKeepsOnlyWhatTheStudentAdded() {
        let side = 64
        let template = [UInt8](repeating: 255, count: side * side)
        var student = template
        for row in 10...12 {
            for column in 10...12 {
                student[row * side + column] = 10
            }
        }

        let ink = InkMaskBuilder.subtract(template: template, student: student, width: side)

        XCTAssertEqual(ink.count, side * side)
        XCTAssertEqual(ink.reduce(0) { $0 + Int($1) }, 9, "Exactly the nine added pixels")
        XCTAssertEqual(ink[10 * side + 10], 1)
        XCTAssertEqual(ink[12 * side + 12], 1)
        XCTAssertEqual(ink[0], 0)
        XCTAssertEqual(ink[9 * side + 10], 0, "The row above the square is untouched")
    }

    func testSubtractIgnoresInkThatIsAlsoPrinted() {
        let side = 64
        var template = [UInt8](repeating: 255, count: side * side)
        var student = template
        for row in 20..<25 {
            for column in 20..<25 {
                template[row * side + column] = 40
                student[row * side + column] = 40
            }
        }

        let ink = InkMaskBuilder.subtract(template: template, student: student, width: side)

        // Nothing changed, and the printed glyph's one-pixel dilation is
        // excluded as well, so the whole 7x7 neighbourhood stays clear.
        for row in 19..<26 {
            for column in 19..<26 {
                XCTAssertEqual(ink[row * side + column], 0, "Printed text is not student ink")
            }
        }
        XCTAssertEqual(ink.reduce(0) { $0 + Int($1) }, 0)
    }

    func testSubtractUsesTheTwentyEightLevelThreshold() {
        let side = 4
        var template = [UInt8](repeating: 255, count: side * side)
        var student = template
        student[0] = 255 - 28   // exactly at the threshold
        student[1] = 255 - 27   // one level short

        let ink = InkMaskBuilder.subtract(template: template, student: student, width: side)

        XCTAssertEqual(ink[0], 1)
        XCTAssertEqual(ink[1], 0)
    }

    func testSubtractSurvivesMismatchedBuffers() {
        let ink = InkMaskBuilder.subtract(template: [255, 255, 255], student: [255, 255])
        XCTAssertEqual(ink.count, 3)
        XCTAssertEqual(ink.reduce(0) { $0 + Int($1) }, 0)
    }

    func testSubtractIsUsableWithoutRowInformation() {
        // The two-argument form the pipeline documents: no stride means no
        // dilation, and the raw arithmetic still holds.
        let ink = InkMaskBuilder.subtract(template: [255, 255], student: [0, 255])
        XCTAssertEqual(ink, [1, 0])
    }

    // MARK: - build(page:pageIndex:blank:)

    /// A page drawn at 1:1 so the bitmap under test is the bitmap described.
    private func page(
        size: CGSize,
        _ draw: (CGContext) -> Void
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            draw(context.cgContext)
        }
    }

    private func brushStroke(in context: CGContext, rect: CGRect) {
        context.setFillColor(UIColor.black.cgColor)
        context.fill(rect)
    }

    func testBuildWithoutABlankTemplateFindsTheStroke() {
        let student = page(size: CGSize(width: 320, height: 420)) { context in
            brushStroke(in: context, rect: CGRect(x: 100, y: 150, width: 80, height: 6))
        }

        let grid = InkMaskBuilder.build(page: student, pageIndex: 2, blank: nil)

        XCTAssertEqual(grid.pageIndex, 2)
        XCTAssertEqual(grid.inkMask.count, InkMaskGrid.maskWidth * InkMaskGrid.maskHeight)
        XCTAssertEqual(grid.printedMask.count, InkMaskGrid.maskWidth * InkMaskGrid.maskHeight)
        XCTAssertEqual(grid.occupancyInk.count, InkMaskGrid.occupancyCols * InkMaskGrid.occupancyRows)
        XCTAssertEqual(grid.occupancyPrinted.count, InkMaskGrid.occupancyCols * InkMaskGrid.occupancyRows)

        let aroundStroke = NormalizedRect(x: 0.29, y: 0.34, width: 0.30, height: 0.06)
        XCTAssertGreaterThan(grid.inkFraction(in: aroundStroke), 0.15, "The stroke must survive thresholding")
        XCTAssertEqual(
            grid.inkFraction(in: NormalizedRect(x: 0.0, y: 0.6, width: 1, height: 0.4)),
            0,
            "Blank paper stays blank"
        )

        // No template means nothing can be called printed.
        XCTAssertEqual(grid.printedMask.reduce(0) { $0 + Int($1) }, 0)
    }

    func testBuildWithAnIdenticalBlankCancelsThePage() {
        let render: () -> UIImage = {
            self.page(size: CGSize(width: 320, height: 420)) { context in
                self.brushStroke(in: context, rect: CGRect(x: 100, y: 150, width: 80, height: 6))
            }
        }
        let student = render()
        let blank = render()

        let grid = InkMaskBuilder.build(page: student, pageIndex: 0, blank: blank)

        XCTAssertEqual(grid.inkMask.reduce(0) { $0 + Int($1) }, 0, "Nothing was added, so nothing is ink")
        XCTAssertGreaterThan(grid.printedMask.reduce(0) { $0 + Int($1) }, 0, "The stroke is printed here")
    }

    func testBuildWithABlankTemplateFindsOnlyTheAddition() {
        let size = CGSize(width: 320, height: 420)
        let blank = page(size: size) { context in
            brushStroke(in: context, rect: CGRect(x: 20, y: 20, width: 280, height: 5))
        }
        let student = page(size: size) { context in
            brushStroke(in: context, rect: CGRect(x: 20, y: 20, width: 280, height: 5))
            brushStroke(in: context, rect: CGRect(x: 100, y: 200, width: 60, height: 5))
        }

        let grid = InkMaskBuilder.build(page: student, pageIndex: 4, blank: blank)

        let answer = NormalizedRect(x: 0.30, y: 0.465, width: 0.22, height: 0.03)
        XCTAssertGreaterThan(grid.inkFraction(in: answer), 0.15, "The student's line is ink")
        let printedLine = NormalizedRect(x: 0.05, y: 0.035, width: 0.9, height: 0.025)
        XCTAssertEqual(grid.inkFraction(in: printedLine), 0, "The question line is not")
        XCTAssertGreaterThan(grid.printedMask.reduce(0) { $0 + Int($1) }, 0)
    }

    func testBuildIsPure() {
        let student = page(size: CGSize(width: 240, height: 320)) { context in
            brushStroke(in: context, rect: CGRect(x: 40, y: 90, width: 120, height: 5))
        }
        let first = InkMaskBuilder.build(page: student, pageIndex: 9, blank: nil)
        let second = InkMaskBuilder.build(page: student, pageIndex: 9, blank: nil)
        XCTAssertEqual(first, second)
    }

    func testBuildOfAnEmptyImageIsTheBlankGrid() {
        let empty = UIImage()
        let grid = InkMaskBuilder.build(page: empty, pageIndex: 5, blank: nil)
        XCTAssertEqual(grid, InkMaskGrid.blank(pageIndex: 5))
    }

    // MARK: - Occupancy

    func testOccupancyIsTheBoxSumOfTheMask() {
        var mask = [UInt8](repeating: 0, count: 8 * 8)
        mask[0] = 1              // top-left cell
        mask[7 * 8 + 7] = 1      // bottom-right cell
        let occupancy = InkMaskBuilder.occupancy(from: mask, maskWidth: 8, maskHeight: 8, cols: 2, rows: 2)
        XCTAssertEqual(occupancy, [1, 0, 0, 1])
    }
}

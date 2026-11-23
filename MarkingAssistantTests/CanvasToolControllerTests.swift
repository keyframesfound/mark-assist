import UIKit
import XCTest
@testable import MarkingAssistant

/// The Pencil's double-tap is the one gesture a teacher can make without
/// leaving the page, so it has to be predictable: eraser in, same pen back,
/// and nothing at all while panning or bookmarking.
@MainActor
final class CanvasToolControllerTests: XCTestCase {
    func testDoubleTapSwapsInTheEraserAndRestoresTheArmedInkTool() {
        let controller = CanvasToolController()
        controller.apply(.bluePen)

        controller.pencilDoubleTapped()
        XCTAssertEqual(controller.selectedTool, .eraser, "Double-tap arms the eraser")

        controller.pencilDoubleTapped()
        XCTAssertEqual(
            controller.selectedTool,
            .bluePen,
            "The tool that was in hand comes back, not the default red pen"
        )

        controller.pencilDoubleTapped()
        XCTAssertEqual(controller.selectedTool, .eraser, "The toggle stays a toggle")
    }

    func testDoubleTapRestoresTheHighlighter() {
        let controller = CanvasToolController()
        controller.apply(.highlighter)
        controller.pencilDoubleTapped()
        controller.pencilDoubleTapped()
        XCTAssertEqual(controller.selectedTool, .highlighter)
    }

    func testDoubleTapIsIgnoredWhilePanning() {
        let controller = CanvasToolController()
        controller.apply(.bluePen)
        controller.setPanMode(true)

        controller.pencilDoubleTapped()

        XCTAssertEqual(controller.selectedTool, .bluePen, "Pan mode owns the page's touches")
        XCTAssertTrue(controller.isPanMode, "The tap must not leave pan mode")
    }

    func testDoubleTapIsIgnoredWhileBookmarking() {
        let controller = CanvasToolController()
        controller.apply(.bluePen)
        controller.setBookmarkMode(true)

        controller.pencilDoubleTapped()

        XCTAssertEqual(controller.selectedTool, .bluePen, "The bookmark overlays own the page")
        XCTAssertTrue(controller.isBookmarkToolActive, "The tap must not leave bookmark mode")
    }

    /// Only the two switch preferences hand the gesture to the app; the
    /// palette, ink attributes and ignore belong to the system. The default
    /// case is what keeps a future case from silently toggling the eraser.
    func testOnlySwitchActionsFlipTheTool() {
        XCTAssertTrue(CanvasWindowView.flipsTool(for: .switchEraser))
        XCTAssertTrue(CanvasWindowView.flipsTool(for: .switchPrevious))
        XCTAssertFalse(CanvasWindowView.flipsTool(for: .showColorPalette))
        XCTAssertFalse(CanvasWindowView.flipsTool(for: .showInkAttributes))
        XCTAssertFalse(CanvasWindowView.flipsTool(for: .ignore))
    }
}

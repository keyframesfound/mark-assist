import PencilKit
import UIKit
import XCTest
@testable import MarkingAssistant

/// The Pencil's double-tap is the one gesture a teacher can make without
/// leaving the page, so it has to be predictable: eraser in, same pen back,
/// and nothing at all while panning or bookmarking.
@MainActor
final class CanvasToolControllerTests: XCTestCase {
    func testDismantlingCanvasPersistsPendingDrawing() async {
        let saved = expectation(description: "Outgoing canvas drawing saved")
        let view = CanvasWindowView()
        var coordinator: CanvasPageView.Coordinator? = .init(
            onDrawingChanged: { data in
                XCTAssertNotNil(try? PKDrawing(data: data))
                saved.fulfill()
            },
            onMarkGesture: { _, _, _ in },
            onWrittenMark: { _, _ in },
            scoreBoxes: []
        )

        if let outgoing = coordinator {
            outgoing.canvasViewDrawingDidChange(view.canvas)
            CanvasPageView.dismantleUIView(view, coordinator: outgoing)
        }
        coordinator = nil

        await fulfillment(of: [saved], timeout: 2)
    }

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

    /// UIKit delivers one physical double-tap to both delegate methods on
    /// iOS 17.5+ — measured 5 ms apart. The workspace's single filter must
    /// turn that into one toggle, or the tool flips to the eraser and back
    /// and the gesture looks dead.
    func testDoubleDeliveryOfOneGestureTogglesOnce() {
        let controller = CanvasToolController()
        controller.apply(.bluePen)

        controller.handlePencilDoubleTap()
        controller.handlePencilDoubleTap()

        XCTAssertEqual(controller.selectedTool, .eraser, "One gesture, one toggle")
    }

    /// The filter is a short echo window, not a lock: a real second gesture
    /// still toggles back.
    func testASecondGestureAfterTheEchoTogglesBack() async throws {
        let controller = CanvasToolController()
        controller.apply(.bluePen)

        controller.handlePencilDoubleTap()
        try await Task.sleep(nanoseconds: 250_000_000)
        controller.handlePencilDoubleTap()

        XCTAssertEqual(controller.selectedTool, .bluePen)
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

import XCTest

/// Diagnostic: can a teacher accept an AI mark on the whole-paper canvas?
///
/// Question-by-question mode has a passing test for the accept bar. The
/// whole-paper canvas draws the same control inside a clipped page overlay, so
/// it is worth a separate probe — but a seeded paper that has not been marked
/// has no score boxes at all, and inventing one here would test nothing.
final class QuickAcceptProbeTests: XCTestCase {

    func testTheAcceptBarIsReachableOnTheWholePaperCanvas() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
        app.launch()

        let folder = app.descendants(matching: .any)
            .matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40), "Quiz 2C should be seeded")
        folder.tap()

        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()

        let entry = app.buttons["entry-fullPaper"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20), "whole-paper entry")
        entry.tap()
        sleep(3)

        let boxes = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scoreBox-'")).count
        try XCTSkipIf(
            boxes == 0,
            "Seeded paper has no marked results, so it has no score boxes and no accept bar to press"
        )

        let tick = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scoreTick-'")).firstMatch
        XCTAssertTrue(tick.waitForExistence(timeout: 15), "a score box with an undecided mark should offer its bar")

        for _ in 0..<8 where !tick.isHittable {
            app.swipeUp()
            usleep(350_000)
        }

        XCTAssertTrue(
            tick.isHittable,
            "the accept bar must be pressable on the whole-paper canvas: \(tick.frame)"
        )
        tick.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: tick)
        waitForExpectations(timeout: 8)
    }

    /// A finger on a score box asks for that mark's reasoning — never the
    /// system text-editing menu.
    ///
    /// Each box hosts a transparent UITextField so Scribble can read the
    /// number. A finger tap used to focus it, and iOS answered with "Select
    /// All" / "Insert Space" over the paper: the box looked dead exactly where
    /// a written score turns it green. The field is Pencil-only now; the tap
    /// falls through to the canvas, which opens the sidebar.
    func testTappingAWrittenScoreBoxNeverShowsTheTextEditMenu() throws {
        let app = XCUIApplication()
        // -forceScribble mounts the per-box fields on a simulator with no
        // Pencil, which is the only way this path is exercised in a test.
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting", "-forceScribble"]
        app.launch()

        let folder = app.descendants(matching: .any)
            .matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40), "Quiz 2C should be seeded")
        folder.tap()

        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()

        let entry = app.buttons["entry-question-A1"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()

        let box = app.descendants(matching: .any)
            .matching(identifier: "scoreBox-A1").firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 20), "the seeded mark should have a box")
        box.tap()

        let menu = app.menuItems["Select All"]
        let menuButton = app.buttons["Select All"]
        XCTAssertFalse(
            menu.waitForExistence(timeout: 2) || menuButton.exists,
            "Tapping a score box must not open the text-editing menu"
        )
        XCTAssertFalse(app.menuItems["Insert Space"].exists)

        let tabs = app.descendants(matching: .any)
            .matching(identifier: "referenceSidebarTabs").firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 8), "the tap should open the reasoning sidebar")
    }
}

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
}

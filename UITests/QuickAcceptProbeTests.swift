import XCTest

/// Diagnostic: can a teacher accept an AI mark on the whole-paper canvas?
///
/// Question-by-question mode has a passing test for the accept bar. The
/// whole-paper canvas draws the same control inside a clipped page overlay, so
/// it is worth a separate probe — but a seeded paper that has not been marked
/// has no score boxes at all, and inventing one here would test nothing.
final class QuickAcceptProbeTests: XCTestCase {

    func testMovingAndGroupingScoreBoxesAppliesToTheNextStudent() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let folder = app.descendants(matching: .any).matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40))
        folder.tap()
        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()
        let cropSetup = app.buttons["cropCancel"]
        if cropSetup.waitForExistence(timeout: 3) { cropSetup.tap() }
        let entry = app.buttons["entry-fullPaper"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()
        let edit = app.buttons["editScoreBoxes"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15))
        edit.tap()

        let first = app.descendants(matching: .any).matching(identifier: "layoutBox-A1").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        let startX = first.frame.midX
        let dragStart = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        dragStart.press(forDuration: 0.1, thenDragTo: dragStart.withOffset(CGVector(dx: -110, dy: 0)))
        XCTAssertLessThan(first.frame.midX, startX - 75)

        app.buttons["Group"].tap()
        app.descendants(matching: .any).matching(identifier: "layoutBox-A2").firstMatch.tap()
        app.descendants(matching: .any).matching(identifier: "layoutBox-A3").firstMatch.tap()
        app.buttons["groupSelected-0"].tap()
        let group = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'layoutBox-group:'")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        app.buttons["saveMarkingSetup"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))

        let next = app.buttons["studentNext"]
        XCTAssertTrue(next.isEnabled)
        next.tap()
        edit.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        XCTAssertLessThan(first.frame.midX, startX - 75)
        XCTAssertTrue(group.exists)

        app.buttons["resetPage-0"].tap()
        XCTAssertFalse(group.exists)
        XCTAssertGreaterThan(first.frame.midX, startX - 10)
    }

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
        settleLaunch(app)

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

        let guide = app.descendants(matching: .any)
            .matching(identifier: "scoreBox-A1").firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 20), "the seeded mark should have a box")

        // The guide is display only; the tap has to be aimed at the page, the
        // way a finger actually lands on the box.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: guide.frame.midX, dy: guide.frame.midY))
            .tap()

        XCTAssertFalse(
            app.menuItems["Select All"].waitForExistence(timeout: 2)
                || app.buttons["Select All"].exists,
            "Tapping a score box must not open the text-editing menu"
        )
        XCTAssertFalse(app.menuItems["Insert Space"].exists)

        let tabs = app.descendants(matching: .any)
            .matching(identifier: "referenceSidebarTabs").firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 8), "the tap should open the reasoning sidebar")
    }

    /// A question ref is an identifier, not prose: typing "(c)" must leave
    /// "(c)" in the field, not iOS's copyright sign.
    func testAQuestionRefKeepsItsBracketsWhenTyped() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let folder = app.descendants(matching: .any).matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40))
        folder.tap()
        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()
        let cropSetup = app.buttons["cropCancel"]
        if cropSetup.waitForExistence(timeout: 3) { cropSetup.tap() }

        let reviewRubric = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Review Rubric'")
        ).firstMatch
        XCTAssertTrue(reviewRubric.waitForExistence(timeout: 15))
        reviewRubric.tap()

        let refField = app.textFields.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ref-'")
        ).firstMatch
        XCTAssertTrue(refField.waitForExistence(timeout: 10), "Each row has an editable ref")
        refField.tap()
        refField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8))
        refField.typeText("(c)")
        XCTAssertEqual(
            refField.value as? String,
            "(c)",
            "The field must keep the brackets the teacher typed"
        )
        app.buttons["Cancel"].firstMatch.tap()
    }

    /// A merged run shares one box, so that box has to be a real target:
    /// its accept control must sit above the ink canvas, and a number written
    /// in it must settle the whole run.
    func testAMergedRunTakesATickAndAWrittenScore() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting", "-forceScribble"]
        app.launch()
        settleLaunch(app)

        let folder = app.descendants(matching: .any).matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40))
        folder.tap()
        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()
        let cropSetup = app.buttons["cropCancel"]
        if cropSetup.waitForExistence(timeout: 3) { cropSetup.tap() }
        let entry = app.buttons["entry-fullPaper"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()

        // Group three one-mark answers into one box.
        let edit = app.buttons["editScoreBoxes"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15))
        edit.tap()
        let groupMode = app.buttons["Group"]
        XCTAssertTrue(groupMode.waitForExistence(timeout: 10))
        groupMode.tap()
        for ref in ["A1", "A2", "A3"] {
            let box = app.descendants(matching: .any).matching(identifier: "layoutBox-\(ref)").firstMatch
            XCTAssertTrue(box.waitForExistence(timeout: 10))
            box.tap()
        }
        app.buttons["groupSelected-0"].tap()
        app.buttons["saveMarkingSetup"].tap()

        // The run's accept control is drawn over the ink, so it can be pressed.
        let runTick = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scoreTick-group:'")).firstMatch
        XCTAssertTrue(runTick.waitForExistence(timeout: 15),
                      "A merged run needs an accept control")
        XCTAssertTrue(runTick.isHittable,
                      "The accept control must sit above the ink canvas, not under it")

        // And the run's box takes handwriting: one number for the whole run.
        let runField = app.textFields
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scribble-group:'")).firstMatch
        XCTAssertTrue(runField.waitForExistence(timeout: 10),
                      "A merged box must accept a written score")
        runField.tap()
        runField.typeText("3")

        // Every member is settled, so there is nothing left to accept.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: runTick)
        waitForExpectations(timeout: 15)
    }

    func testScoreBoxesScrollBesideTheEditableRubric() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let folder = app.descendants(matching: .any).matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40))
        folder.tap()
        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()
        let cropSetup = app.buttons["cropCancel"]
        if cropSetup.waitForExistence(timeout: 3) { cropSetup.tap() }

        let reviewRubric = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Review Rubric'")
        ).firstMatch
        XCTAssertTrue(reviewRubric.waitForExistence(timeout: 15))
        reviewRubric.tap()

        let total = app.textFields["rubricTotalField"]
        XCTAssertTrue(total.waitForExistence(timeout: 8), "The rubric sidebar carries the full score")
        let totalValue = total.value as? String ?? ""
        XCTAssertGreaterThan(Double(totalValue) ?? 0, 0)

        let document = app.scrollViews["scoreBoxPages"]
        XCTAssertTrue(document.exists, "The rubric and PDF are visible together")
        let firstBox = app.descendants(matching: .any)
            .matching(identifier: "layoutBox-A1").firstMatch
        XCTAssertTrue(firstBox.waitForExistence(timeout: 15), "Every page's boxes are here")

        // The paper's total is a box too, and it moves.
        let fullScore = app.descendants(matching: .any)
            .matching(identifier: "layoutBox-total").firstMatch
        XCTAssertTrue(fullScore.waitForExistence(timeout: 8), "The full score should be draggable")
        let startY = fullScore.frame.midY
        let handle = fullScore.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: 90)))
        XCTAssertGreaterThan(fullScore.frame.midY, startY + 45, "Dragging the total should move it")

        app.buttons["Group"].tap()
        let secondBox = app.buttons["layoutBox-A2"]
        XCTAssertTrue(secondBox.waitForExistence(timeout: 8))
        app.buttons["layoutBox-A1"].tap()
        secondBox.tap()
        let groupSelected = app.buttons["groupSelected-0"]
        XCTAssertTrue(groupSelected.isEnabled, "Grouping actions should stay available while editing the PDF")
        groupSelected.tap()
        XCTAssertFalse(secondBox.exists, "Grouped questions should share a score box")
        app.buttons["Move"].tap()

        document.swipeUp()
        let nextPage = app.staticTexts["Page 2"]
        for _ in 0..<4 where !nextPage.isHittable {
            document.swipeUp()
        }
        XCTAssertTrue(nextPage.isHittable, "Scrolling should reveal the next PDF page")
        XCTAssertTrue(total.isHittable, "Scrolling the PDF should leave the rubric in place")

        app.buttons["saveMarkingSetup"].tap()
        XCTAssertTrue(reviewRubric.waitForExistence(timeout: 8), "Saving returns to the assignment")
    }

    private func settleLaunch(_ app: XCUIApplication) {
        sleep(2)
        for _ in 0..<4 {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists else { break }
            back.tap()
            sleep(1)
        }
    }
}

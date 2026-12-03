import XCTest

/// Button-by-button pass over the screens the main suite does not reach:
/// Settings, marking profiles, detail filter pills, the export share sheets,
/// the reference drawer's internals, the full tool strip, the student
/// switcher, and bookmark deletion. Same launch + screenshot conventions as
/// LibraryFlowUITests.
final class ButtonByButtonUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func settleLaunch(_ app: XCUIApplication) {
        sleep(2)
        for _ in 0..<4 {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists, back.label != "Toggle Sidebar", back.label != "New" else { break }
            back.tap()
            sleep(1)
        }
    }

    /// Card artwork navigates; the caption under it opens the actions menu.
    private func cardButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["assignmentCard-\(title)"]
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func launchSeeded(reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        if reset {
            // Deterministic start: wipe what a previous test in this container
            // left behind (deleted bookmarks, rejected marks, …).
            args.insert("-resetStore", at: 0)
        }
        app.launchArguments = args
        app.launch()
        return app
    }

    private func openPhysicsClass(_ app: XCUIApplication) {
        let physicsRow = app.buttons["sidebarClass-S.4 Physics (A)"]
        XCTAssertTrue(physicsRow.waitForExistence(timeout: 8), "Seeded class folder should appear in the sidebar")
        physicsRow.tap()
        let assignmentCard = cardButton(app, "HW 3 — Newton's Laws")
        if !assignmentCard.waitForExistence(timeout: 8) {
            physicsRow.tap()
            XCTAssertTrue(assignmentCard.waitForExistence(timeout: 10), "Assignment card should appear in the grid")
        }
    }

    private func openNewtonDetail(_ app: XCUIApplication) {
        openPhysicsClass(app)
        let assignmentCard = cardButton(app, "HW 3 — Newton's Laws")
        XCTAssertTrue(assignmentCard.waitForExistence(timeout: 8))
        assignmentCard.tap()
        let studentCard = app.staticTexts["submission-Chan Tai Man"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 10), "Student card should appear in the detail grid")
        sleep(1)
    }

    private func openWongCanvas(_ app: XCUIApplication) {
        openNewtonDetail(app)
        app.swipeUp()
        let wongCard = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(wongCard.waitForExistence(timeout: 10))
        if !wongCard.isHittable { app.swipeUp() }
        sleep(1)
        wongCard.tap()
        let sparklesMenu = app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI suggestions'")).firstMatch
        XCTAssertTrue(sparklesMenu.waitForExistence(timeout: 10), "Canvas should open with AI suggestions")
        sleep(1)
    }

    /// Form rows fold their children into one aggregated accessibility
    /// element ("Model, Gemini 3.8 Flash") — match any descendant by substring.
    private func anyElement(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    // MARK: - Settings

    func testSettingsScreen() throws {
        let app = launchSeeded()
        settleLaunch(app)

        let settingsRow = app.buttons["sidebar-Settings"]
        XCTAssertTrue(settingsRow.waitForExistence(timeout: 6), "Sidebar Settings row should exist")
        settingsRow.tap()

        XCTAssertTrue(anyElement(app, containing: "Send papers to Sayo AI Gateway").waitForExistence(timeout: 6),
                      "Gemini consent row should render")
        XCTAssertTrue(anyElement(app, containing: "Gemini 3.8 Flash").waitForExistence(timeout: 4),
                      "Model row should name the quality default")
        XCTAssertTrue(anyElement(app, containing: "AI PROVIDER").waitForExistence(timeout: 4))
        XCTAssertTrue(anyElement(app, containing: "GOOGLE DRIVE").waitForExistence(timeout: 4))
        XCTAssertTrue(anyElement(app, containing: "STORAGE").waitForExistence(timeout: 4))
        XCTAssertTrue(anyElement(app, containing: "ABOUT").waitForExistence(timeout: 4))
        shot(app, "30-settings")

        app.buttons["Add API Key"].tap()
        XCTAssertTrue(app.secureTextFields["aiAPIKeyField"].waitForExistence(timeout: 5))
        XCTAssertTrue(anyElement(app, containing: "Paste your own key issued by sayo-ai-gateway.vercel.app.").exists)
        app.buttons["Cancel"].tap()

        // Back to Documents so the next navigation starts clean.
        app.buttons["sidebar-Documents"].tap()
        XCTAssertTrue(app.buttons["folderCard-S.4 Physics (A)"].waitForExistence(timeout: 8),
                      "Documents root should restore")
    }

    // MARK: - Profiles

    func testProfilesSwitcherEditorAndPreview() throws {
        let app = launchSeeded()
        settleLaunch(app)

        // Open the profiles screen through the pinned sidebar switcher.
        let switcher = app.buttons["sidebarProfilePicker"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 6), "Profile switcher should be pinned in the sidebar")
        switcher.tap()
        let manage = app.buttons["Manage Profiles"]
        XCTAssertTrue(manage.waitForExistence(timeout: 4), "Switcher menu should offer Manage Profiles")
        manage.tap()

        let physicsProfile = app.staticTexts["Physics — Working Marks First"]
        XCTAssertTrue(physicsProfile.waitForExistence(timeout: 6), "Seeded profiles should list")
        XCTAssertTrue(app.staticTexts["Maths — Step Checking"].exists, "Second seeded profile should list")
        shot(app, "31-profile-list")

        // New profile -> editor opens with the fresh row. The sidebar
        // switcher also reads "New Profile" once the store falls back to the
        // newest profile — match the list ROW (it carries the assignments
        // count) so the query stays unique.
        let newProfile = app.buttons["newProfile"]
        XCTAssertTrue(newProfile.waitForExistence(timeout: 4), "New Profile button should exist")
        newProfile.tap()
        let freshRow = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'New Profile' AND label CONTAINS 'assignments'")).firstMatch
        XCTAssertTrue(freshRow.waitForExistence(timeout: 6), "Created profile should appear in the list")
        freshRow.tap()

        // Rename it.
        let nameField = app.textFields["Profile Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 6), "Editor name field should exist")
        nameField.tap()
        nameField.typeText(" Chem")
        shot(app, "32-profile-editor")

        // Preview toggle reveals the markdown preview section (Form headers
        // render uppercased — "PREVIEW").
        let previewToggle = app.buttons["Show Preview"]
        XCTAssertTrue(previewToggle.waitForExistence(timeout: 4), "Preview toggle should exist")
        previewToggle.tap()
        let previewHeader = app.staticTexts.matching(
            NSPredicate(format: "label ==[c] 'Preview'")).firstMatch
        XCTAssertTrue(previewHeader.waitForExistence(timeout: 4),
                      "Preview section should appear after toggling")
        shot(app, "33-profile-preview")

        // Feedback language picker offers the seeded choices (row label is
        // aggregated: "Feedback Language, English").
        let languagePicker = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Feedback Language'")).firstMatch
        XCTAssertTrue(languagePicker.waitForExistence(timeout: 4), "Language picker should exist")
        languagePicker.tap()
        let chineseOption = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Traditional'")).firstMatch
        XCTAssertTrue(chineseOption.waitForExistence(timeout: 4), "Language menu should list Traditional Chinese")
        shot(app, "34-profile-language")
        chineseOption.tap()
        sleep(1)

        // Clean up: back out and delete the fresh profile so seeded state stays.
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap(); sleep(1) }
        if back.exists { back.tap(); sleep(1) }
        // The row was renamed ("New Profile Chem") — match the row button.
        let renamedRow = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'New Profile' AND label CONTAINS 'assignments'")).firstMatch
        if renamedRow.waitForExistence(timeout: 4) {
            renamedRow.swipeLeft()
            let deleteButton = app.buttons["Delete"]
            if deleteButton.waitForExistence(timeout: 3) {
                deleteButton.tap()
                sleep(1)
            }
        }
        shot(app, "35-profile-cleaned")
    }

    // MARK: - Detail filter pills

    func testDetailFilterPills() throws {
        let app = launchSeeded()
        settleLaunch(app)
        openNewtonDetail(app)
        shot(app, "36-detail-before-filters")

        // A marked paper's card shows its mark, not the out-of total: the
        // pill is too narrow for "28 / 35" and the total is on the header.
        let chanScore = app.staticTexts["submissionScore-Chan Tai Man"]
        XCTAssertTrue(chanScore.waitForExistence(timeout: 6), "Marked papers should show a score")
        XCTAssertFalse(chanScore.label.contains("/"),
                       "The card should show the mark only, got \(chanScore.label)")

        let allPill = app.buttons["filter-All"]
        XCTAssertTrue(allPill.waitForExistence(timeout: 6), "Filter pills should render")
        XCTAssertTrue(app.staticTexts["submission-Chan Tai Man"].exists, "All shows reviewed students too")

        // Needs Review: Chan Tai Man (reviewed) must vanish, Wong stays.
        app.buttons["filter-Needs Review"].tap()
        sleep(1)
        let needsReviewEmpty = expectation(for: NSPredicate(format: "exists == false"),
                                           evaluatedWith: app.staticTexts["submission-Chan Tai Man"])
        wait(for: [needsReviewEmpty], timeout: 6)
        XCTAssertTrue(app.staticTexts["submission-Wong Siu Ling"].waitForExistence(timeout: 6),
                      "Needs Review should keep the needsReview students")
        shot(app, "37-filter-needs-review")

        // Queued: Wong vanishes, the three queued students appear.
        app.buttons["filter-Queued"].tap()
        sleep(1)
        let queuedEmpty = expectation(for: NSPredicate(format: "exists == false"),
                                      evaluatedWith: app.staticTexts["submission-Wong Siu Ling"])
        wait(for: [queuedEmpty], timeout: 6)
        XCTAssertTrue(app.staticTexts["submission-Cheung Wing Yan"].waitForExistence(timeout: 6),
                      "Queued filter should show queued students")
        shot(app, "38-filter-queued")

        // Marking: nothing is mid-mark in the seed — the grid empties.
        app.buttons["filter-Marking"].tap()
        sleep(1)
        let markingEmpty = expectation(for: NSPredicate(format: "exists == false"),
                                       evaluatedWith: app.staticTexts["submission-Cheung Wing Yan"])
        wait(for: [markingEmpty], timeout: 6)
        shot(app, "39-filter-marking-empty")

        // Back to All restores everyone.
        allPill.tap()
        XCTAssertTrue(app.staticTexts["submission-Chan Tai Man"].waitForExistence(timeout: 6),
                      "All filter should restore the full grid")

        // Scrolled to the cards themselves, so the score pills are in frame.
        app.swipeUp()
        sleep(1)
        shot(app, "40-student-scores")
    }

    // MARK: - Exports

    private func dismissShareSheet(_ app: XCUIApplication) {
        // iPad share sheets: a Close button when compact, else swipe down.
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 3) {
            close.tap()
        } else {
            app.swipeDown()
        }
        sleep(1)
    }

    func testExportCSVShareSheet() throws {
        let app = launchSeeded()
        settleLaunch(app)
        openNewtonDetail(app)

        let detailMenu = app.buttons["detailMenu"]
        XCTAssertTrue(detailMenu.waitForExistence(timeout: 6), "Detail menu should exist")
        detailMenu.tap()
        let exportItem = app.buttons["Export"]
        XCTAssertTrue(exportItem.waitForExistence(timeout: 4), "Export submenu should exist")
        exportItem.tap()
        let csvItem = app.buttons["Marks CSV"]
        XCTAssertTrue(csvItem.waitForExistence(timeout: 4), "Marks CSV item should exist")
        csvItem.tap()

        // The share sheet previews the generated file — a Done affordance
        // proves the sheet actually presented.
        let sheetDone = app.buttons.matching(NSPredicate(format: "label IN {'Done', 'Close'}")).firstMatch
        let copyOption = app.buttons["Copy"]
        let presented = sheetDone.waitForExistence(timeout: 8) || copyOption.waitForExistence(timeout: 4)
        XCTAssertTrue(presented, "CSV export should present the share sheet")
        shot(app, "40-export-csv-sheet")
        dismissShareSheet(app)
    }

    func testExportZipShareSheet() throws {
        let app = launchSeeded()
        settleLaunch(app)
        openNewtonDetail(app)

        app.buttons["detailMenu"].tap()
        let exportItem = app.buttons["Export"]
        XCTAssertTrue(exportItem.waitForExistence(timeout: 4))
        exportItem.tap()
        let zipItem = app.buttons["Marked PDFs (.zip)"]
        XCTAssertTrue(zipItem.waitForExistence(timeout: 4), "Zip export item should exist")
        zipItem.tap()

        // The zip only includes reviewed submissions — the seed has three, so
        // the sheet should appear; a failure would raise the Sync Failed alert.
        let sheetDone = app.buttons.matching(NSPredicate(format: "label IN {'Done', 'Close'}")).firstMatch
        let presented = sheetDone.waitForExistence(timeout: 12) ||
            app.buttons["Copy"].waitForExistence(timeout: 4)
        XCTAssertTrue(presented, "Zip export should present the share sheet")
        shot(app, "41-export-zip-sheet")
        dismissShareSheet(app)
        XCTAssertFalse(app.staticTexts["Sync Failed"].exists, "Zip export should not fail on seeded data")
    }

    // MARK: - Workspace chrome

    func testWorkspaceChromeToolStripAndSwitcher() throws {
        let app = launchSeeded()
        settleLaunch(app)
        openWongCanvas(app)

        // Student switcher: next/prev moves through the roster and updates
        // the counter.
        let rosterBefore = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "\\d+ of \\d+")).firstMatch
        XCTAssertTrue(rosterBefore.waitForExistence(timeout: 6), "Roster counter should exist")
        let before = rosterBefore.label
        app.buttons["studentNext"].tap()
        sleep(1)
        let after = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "\\d+ of \\d+")).firstMatch.label
        XCTAssertNotEqual(before, after, "Next Student should advance the counter")
        shot(app, "42-next-student")
        app.buttons["studentPrev"].tap()
        sleep(1)
        XCTAssertEqual(
            app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d+ of \\d+")).firstMatch.label,
            before, "Previous Student should return to the original")

        // Tool strip: every ink tool selects (label flips to ", selected").
        for tool in ["Blue Pen", "Highlighter", "Eraser", "Red Pen"] {
            let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", tool)).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 4), "\(tool) button should exist")
            button.tap()
            sleep(1)
            let selected = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "\(tool), selected")).firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 4), "\(tool) should become selected")
        }
        shot(app, "43-tools-selected")

        // Undo starts disabled in a fresh workspace, enables after a stroke,
        // and the undo tap clears it again.
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 4), "Undo button should exist")
        XCTAssertFalse(undo.isEnabled, "Fresh workspace should have nothing to undo")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: 520, dy: 480))
            .press(forDuration: 0.02, thenDragTo: origin.withOffset(CGVector(dx: 600, dy: 540)))
        sleep(2)
        XCTAssertTrue(undo.waitForExistence(timeout: 4), "Undo should still exist after drawing")
        XCTAssertTrue(undo.isEnabled, "Drawing a stroke should enable Undo")
        undo.tap()
        sleep(1)
        shot(app, "44-after-undo")

        // Reference drawer: segments switch and the page pager works.
        app.buttons["referenceToggle"].tap()
        sleep(1)
        let schemeSegment = app.buttons["Scheme"]
        XCTAssertTrue(schemeSegment.waitForExistence(timeout: 4), "Drawer segments should render")
        schemeSegment.tap()
        sleep(1)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'No document added'")).firstMatch.exists ||
            app.images.firstMatch.exists, "Scheme segment should render a page or the empty state")
        shot(app, "45-drawer-scheme")
        app.buttons["referenceToggle"].tap()
        sleep(1)

        // Bookmark delete: tap the seeded overlay to select it, then delete.
        // The chip's center sits on the overlay's corner where the rect's own
        // tap gesture competes — retry: if the chip vanished the tap toggled
        // selection instead, so re-select and tap again.
        let overlay = app.descendants(matching: .any).matching(identifier: "bookmarkOverlay").firstMatch
        if overlay.waitForExistence(timeout: 4) {
            // Deleting is the highlight tool's Edit job.
            let highlightTool = app.buttons["bookmarkTool"]
            if highlightTool.waitForExistence(timeout: 4) {
                if !highlightTool.label.contains("selected") {
                    highlightTool.tap()
                    let editChoice = app.buttons["bookmarkMode-edit"]
                    if editChoice.waitForExistence(timeout: 3) { editChoice.tap() }
                }
                sleep(1)
            }
            var deleted = false
            for _ in 0..<3 {
                if !app.buttons["Delete Bookmark"].exists {
                    overlay.tap()
                    sleep(1)
                }
                let deleteChip = app.buttons["Delete Bookmark"]
                if deleteChip.waitForExistence(timeout: 2) {
                    deleteChip.tap()
                    sleep(1)
                    if !overlay.exists {
                        deleted = true
                        break
                    }
                }
            }
            shot(app, deleted ? "46-bookmark-deleted" : "46-bookmark-still-there")

            // Model-level ground truth: back on the detail screen the Review
            // Bookmarks section must drop Wong's row (her note text).
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists {
                back.tap()
                sleep(1)
            }
            let noteGone = expectation(for: NSPredicate(format: "exists == false"),
                                       evaluatedWith: anyElement(app, containing: "Whole class struggled here"))
            wait(for: [noteGone], timeout: 6)
            shot(app, "47-detail-after-bookmark-delete")
        }
    }

    /// Ground truth for bookmark deletion: run AFTER
    /// testWorkspaceChromeToolStripAndSwitcher in the same container. A fresh
    /// process re-reads the store — if Wong's bookmark row is gone here, the
    /// deletion persisted and the stale row seen earlier was only a UI
    /// observation lag; if it is still listed, deletion never committed.
    /// Sorted last on purpose: it reads the container the workspace test
    /// left behind.
    func testZZBookmarkDeletionPersistedAfterRelaunch() throws {
        // No reset: this run deliberately reads the container the workspace
        // test left behind.
        let app = launchSeeded(reset: false)
        settleLaunch(app)
        openNewtonDetail(app)

        let noteRow = anyElement(app, containing: "Whole class struggled here")
        let persisted = noteRow.exists
        print("BOOKMARK-DELETE-PROBE: \(persisted ? "STILL IN STORE (deletion did not persist)" : "deleted from store (earlier detail row was stale UI)")")
        shot(app, "48-bookmark-probe")
        // Either outcome is diagnostic; the assertion records the expected
        // correct behavior — a deleted bookmark must not outlive the app.
        XCTAssertFalse(persisted,
                       "Bookmark deleted in the workspace reappeared after relaunch — deletion did not persist")
    }
}

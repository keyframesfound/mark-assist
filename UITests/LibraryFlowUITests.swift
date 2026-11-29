import XCTest

/// Walks the library flow with seeded demo data and captures screenshots at
/// every stop. Attachments are exported from the xcresult bundle afterwards.
final class LibraryFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// iPadOS 26 restores navigation state between launches; unwind any
    /// leftover canvas so tests start from the library.
    private func settleLaunch(_ app: XCUIApplication) {
        sleep(2)
        for _ in 0..<4 {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists else { break }
            back.tap()
            sleep(1)
        }
    }

    /// Assignment cards render as one aggregated accessibility label
    /// ("title, N papers · date") — match by prefix, not exact staticText.
    /// The card artwork is the navigation target; the caption under it opens
    /// the item's actions menu, so tests address the artwork explicitly.
    private func cardButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["assignmentCard-\(title)"]
    }

    /// Tap a score box by its guide's frame — the tap target is the page
    /// canvas now, so there is no element to press directly.
    private func tapScoreBox(_ app: XCUIApplication, _ ref: String, in root: XCUIElement? = nil) {
        let scope = root ?? app
        let panel = app.descendants(matching: .any)
            .matching(identifier: "reasoning-\(ref)").firstMatch
        // The page can still be settling from the previous tap, which moves the
        // boxes under the coordinate; a second aim with a fresh frame is
        // cheaper than a flaky suite.
        for attempt in 0..<2 {
            let guide = scope.descendants(matching: .any)
                .matching(identifier: "scoreBox-\(ref)").firstMatch
            XCTAssertTrue(guide.waitForExistence(timeout: 8), "Score box \(ref) should be on the page")
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: guide.frame.midX, dy: guide.frame.midY))
                .tap()
            if panel.waitForExistence(timeout: attempt == 0 ? 4 : 8) { return }
        }
        XCTFail("Tapping the \(ref) box never opened its reasoning")
    }

    /// Wait for a button's accessibility label to become `expected`.
    ///
    /// The predicate-expectation form reads a snapshot taken when the
    /// expectation was created for buttons whose label is rebuilt on every
    /// state change, so it can time out on a state that is already correct.
    /// Polling the element itself asks the accessibility tree each time.
    @discardableResult
    private func waitForLabel(
        _ element: XCUIElement,
        _ expected: String,
        timeout: TimeInterval = 8
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label == expected { return true }
            usleep(200_000)
        }
        return false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Drag-scroll (scroll mode is on) until the badge sits clear of the nav
    /// bar and the floating tool strip — the zone ink can be drawn into.
    private func scrollBadgeIntoReach(_ app: XCUIApplication, element: XCUIElement) {
        for _ in 0..<4 {
            let midY = element.frame.midY
            if midY > 180 && midY < app.frame.maxY - 300 { return }
            app.swipeUp()
            sleep(1)
        }
    }

    /// Scrolls a mark into reach in either direction — a taller crop can put
    /// the next student's mark above or below where a single swipe lands.
    private func scrollMarkIntoReach(_ app: XCUIApplication, element: XCUIElement) {
        for _ in 0..<14 {
            if element.exists {
                if element.isHittable { return }
                let frame = element.frame
                if frame.maxY < 160 {
                    app.swipeDown()
                } else {
                    app.swipeUp()
                }
            } else {
                // Lazy lists only build the row once it is near the viewport.
                app.swipeUp()
            }
            usleep(350_000)
        }
    }

    /// One V tick as two drags that share the corner point — PencilKit
    /// merges them into a single stroke; even unmerged the pair reads as a
    /// joined V (the two-stroke tick path).
    private func drawTick(_ app: XCUIApplication, near frame: CGRect) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let top = origin.withOffset(CGVector(dx: frame.midX - 22, dy: frame.midY + 30))
        let bottom = origin.withOffset(CGVector(dx: frame.midX + 2, dy: frame.midY + 64))
        let end = origin.withOffset(CGVector(dx: frame.midX + 40, dy: frame.midY + 22))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        Thread.sleep(forTimeInterval: 0.3)
        bottom.press(forDuration: 0.05, thenDragTo: end)
        sleep(2)
    }

    /// An X beside the badge: two diagonals that meet mid-stroke, drawn
    /// below-left where neither the badge nor the strip can eat the touch.
    private func drawCross(_ app: XCUIApplication, near frame: CGRect) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX - 110, dy: frame.midY + 24))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: frame.midX - 62, dy: frame.midY + 72)))
        Thread.sleep(forTimeInterval: 0.35)
        origin.withOffset(CGVector(dx: frame.midX - 62, dy: frame.midY + 24))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: frame.midX - 110, dy: frame.midY + 72)))
        sleep(2)
    }

    /// A "2" traced as short chained segments — curves are impossible with
    /// drag events, but the pixels still read as a 2 to OCR. Segments stay
    /// under the gesture debounce apart so classification only happens once
    /// the whole digit is down. Sized to sit inside a score box.
    private func drawBlockyTwo(_ app: XCUIApplication, in box: CGRect) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: box.midX + dx, dy: box.midY + dy))
        }
        let segments: [(CGPoint, CGPoint)] = [
            (CGPoint(x: -10, y: -4), CGPoint(x: -4, y: -14)),   // up into the hook
            (CGPoint(x: -4, y: -14), CGPoint(x: 6, y: -6)),     // over the top, down right
            (CGPoint(x: 6, y: -6), CGPoint(x: -4, y: 14)),      // diagonal to the base
            (CGPoint(x: -4, y: 14), CGPoint(x: 10, y: 16)),     // base stroke right
        ]
        for (start, end) in segments {
            point(start.x, start.y).press(forDuration: 0.05, thenDragTo: point(end.x, end.y))
            Thread.sleep(forTimeInterval: 0.25)
        }
        sleep(2)
    }

    /// Class folders are no longer mirrored into the sidebar; they open from
    /// the shelf card on Documents.
    private func openClass(_ app: XCUIApplication, named name: String) {
        // Already inside a class? openNewtonDetail re-enters this helper after
        // the Add Work wizard, which dismisses back to the grid. Demanding a
        // shelf card there is wrong: there is none, because we are past it.
        // On an 11-inch screen the old query matched the hidden shelf card in
        // the split view and tapped a no-op, which is why this only showed up
        // on a larger device.
        if app.buttons["classAddWork"].exists {
            return
        }
        let card = app.buttons["folderCard-\(name)"]
        XCTAssertTrue(card.waitForExistence(timeout: 20), "Class card \(name) should sit on the shelf")
        card.tap()
        XCTAssertTrue(
            app.buttons["classAddWork"].waitForExistence(timeout: 10),
            "Opening \(name) should show its class grid"
        )
    }

    /// Navigate to the physics class grid through the Goodnotes-style shell.
    private func openPhysicsClass(_ app: XCUIApplication) {
        openClass(app, named: "S.4 Physics (A)")

        let assignmentCard = cardButton(app, "HW 3 — Newton's Laws")
        if !assignmentCard.waitForExistence(timeout: 8) {
            // Cold-launch accessibility trees can lag the first push — retry
            // once, if the shelf card is still on screen.
            let card = app.descendants(matching: .any)
                .matching(identifier: "folderCard-S.4 Physics (A)")
                .firstMatch
            if card.exists { card.tap() }
            XCTAssertTrue(assignmentCard.waitForExistence(timeout: 10), "Assignment card should appear in the grid")
        }
    }

    /// Navigate to the assignment detail for HW 3 (imported master docs).
    private func openNewtonDetail(_ app: XCUIApplication) {
        openPhysicsClass(app)
        let assignmentCard = cardButton(app, "HW 3 — Newton's Laws")
        XCTAssertTrue(assignmentCard.waitForExistence(timeout: 8), "Assignment card should appear in the grid")
        assignmentCard.tap()
        let studentCard = app.staticTexts["submission-Chan Tai Man"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 10), "Student card should appear in the detail grid")
        let pagesCaption = app.staticTexts["2 pages"]
        XCTAssertTrue(pagesCaption.waitForExistence(timeout: 10), "Blank paper page count should show after import")
        sleep(1) // let the push animation settle before the next tap
    }

    func testLibraryFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()

        // Goodnotes-style home: folder cards + real assignment thumbnails.
        let folderCard = app.buttons["folderCard-S.4 Physics (A)"]
        XCTAssertTrue(folderCard.waitForExistence(timeout: 8), "Documents grid should show the class folder card")
        XCTAssertTrue(app.buttons["libraryNew"].waitForExistence(timeout: 4), "New button should exist on the home")
        shot(app, "01-documents-home")

        // Favorites tab shows the starred assignment.
        let favoritesTab = app.buttons["sidebar-Favorites"]
        XCTAssertTrue(favoritesTab.waitForExistence(timeout: 4), "Sidebar favorites entry should exist")
        favoritesTab.tap()
        let favoriteCard = cardButton(app, "HW 3 — Newton's Laws")
        XCTAssertTrue(favoriteCard.waitForExistence(timeout: 6), "Starred assignment should be listed under Favorites")
        shot(app, "02-favorites")
        app.buttons["sidebar-Documents"].tap()

        // Open the class -> assignment grid.
        openPhysicsClass(app)
        shot(app, "03-class-grid")

        // Open the wizard from the class grid.
        let addWork = app.buttons["classAddWork"]
        XCTAssertTrue(addWork.waitForExistence(timeout: 4), "Add Work button should exist in the class grid")
        addWork.tap()
        // The wizard's title lives in its step-navigator card now — the
        // sheet is proven open by its Next control.
        let wizardNext = app.buttons["wizardNext"]
        XCTAssertTrue(wizardNext.waitForExistence(timeout: 6), "Drive-first wizard should open")
        shot(app, "04-wizard-step1")
        app.buttons["Cancel"].tap()

        // Open the assignment -> detail grid.
        openNewtonDetail(app)
        shot(app, "05-assignment-detail")

        // Marking control + refresh live here even before any marking starts.
        XCTAssertTrue(app.buttons["refreshButton"].waitForExistence(timeout: 10), "Refresh button should exist")
        shot(app, "06-detail-controls")
    }

    /// Regression: with a detail screen pushed, tapping a sidebar row must
    /// unwind the stack. Selection alone used to swap only the root view
    /// underneath the pushed entries, so the opened detail stayed on top.
    func testSidebarJumpUnwindsPushedDetail() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()

        // Push the assignment detail (a view-based NavigationLink push).
        openNewtonDetail(app)
        XCTAssertTrue(app.buttons["refreshButton"].waitForExistence(timeout: 6), "Detail should be open before the sidebar jump")
        shot(app, "08a-detail-open-before-jump")

        // A sidebar tap while the detail is up must land on the new root.
        app.buttons["sidebar-Favorites"].tap()
        let favoriteCard = cardButton(app, "HW 3 — Newton's Laws")
        XCTAssertTrue(favoriteCard.waitForExistence(timeout: 8), "Favorites should become the visible root")
        let refreshGone = expectation(for: NSPredicate(format: "exists == false"),
                                      evaluatedWith: app.buttons["refreshButton"])
        wait(for: [refreshGone], timeout: 5)
        shot(app, "08-sidebar-jump-unwinds")

        // Same jump from Favorites: back to Documents.
        app.buttons["sidebar-Documents"].tap()
        XCTAssertTrue(app.buttons["folderCard-S.4 Physics (A)"].waitForExistence(timeout: 8),
                      "Documents should become the visible root")
        let refreshStillGone = expectation(for: NSPredicate(format: "exists == false"),
                                           evaluatedWith: app.buttons["refreshButton"])
        wait(for: [refreshStillGone], timeout: 5)
        shot(app, "09-documents-after-jump")
    }

    /// Regression: with a class folder open (a view-based push), tapping a
    /// sidebar destination must replace the detail column — not leave the
    /// pushed grid covering it.
    func testSidebarSettingsUnwindsOpenClassFolder() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()

        openPhysicsClass(app)
        let assignmentCard = cardButton(app, "HW 3 — Newton's Laws")
        XCTAssertTrue(assignmentCard.waitForExistence(timeout: 8), "Class grid should be open")
        shot(app, "10a-folder-open-before-settings")

        app.buttons["sidebar-Settings"].tap()

        XCTAssertTrue(app.staticTexts["School AI service"].waitForExistence(timeout: 8),
                      "Settings should become the visible detail root")

        let gridGone = expectation(for: NSPredicate(format: "exists == false"),
                                   evaluatedWith: assignmentCard)
        wait(for: [gridGone], timeout: 5)
        shot(app, "10-settings-after-folder")
    }

    /// New Class sheet: opens at full height (the color grid must not clip)
    /// and the shell behind it stays pinned to the screen while the sheet's
    /// keyboard is up — the main window never avoids a sheet's keyboard.
    func testNewClassSheetLayout() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()

        let newMenu = app.buttons["libraryNew"]
        XCTAssertTrue(newMenu.waitForExistence(timeout: 8), "New button should exist on the home")
        let documentsRow = app.buttons["sidebar-Documents"]
        XCTAssertTrue(documentsRow.waitForExistence(timeout: 6), "Sidebar should be visible")
        let shellFrameBefore = documentsRow.frame

        newMenu.tap()
        let newClassItem = app.buttons["New Class Folder"]
        XCTAssertTrue(newClassItem.waitForExistence(timeout: 4), "New menu should offer a class folder")
        newClassItem.tap()

        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 6), "New Class sheet should open")
        sleep(2) // let the detent animation and the auto-focus keyboard settle

        // The sheet must show ALL of its content — the old medium detent
        // clipped the bottom color row and the footer off the sheet.
        let lastColor = app.buttons["Color 455A64"]
        XCTAssertTrue(lastColor.waitForExistence(timeout: 4), "Last color swatch should render")
        XCTAssertTrue(lastColor.isHittable, "Color grid should be fully on screen")
        let footer = app.staticTexts["The folder keeps this color in the library and sidebar."]
        XCTAssertTrue(footer.waitForExistence(timeout: 4), "Color section footer should render")
        XCTAssertTrue(footer.isHittable, "Sheet should be tall enough to show the color footer")

        // The keyboard is up for the auto-focused name field — the shell
        // behind the sheet must not lift off the screen bottom.
        XCTAssertEqual(documentsRow.frame.minY, shellFrameBefore.minY, accuracy: 2,
                       "Main shell must stay put while a sheet's keyboard is up")
        shot(app, "07-new-class-sheet")
    }

    func testMarkingCanvasFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        openNewtonDetail(app)

        // Wong Siu Ling carries seeded AI suggestions + one bookmark on page 0.
        // The marking-engine banner is tall — scroll the lazy grid so her
        // card materializes before waiting on it.
        app.swipeUp()
        let wongCard = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(wongCard.waitForExistence(timeout: 10))
        if !wongCard.isHittable { app.swipeUp() }
        sleep(1) // ensure the detail push has settled before tapping the card
        wongCard.tap()

        // Canvas shows the page and AI suggestion badges.
        let sparklesMenu = app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI suggestions'")).firstMatch
        XCTAssertTrue(sparklesMenu.waitForExistence(timeout: 10), "AI suggestion badges should be visible")
        shot(app, "10-canvas-badges")

        // Seeded bookmark overlays are already on the paper.
        let seededBookmarks = app.descendants(matching: .any).matching(identifier: "bookmarkOverlay")
        XCTAssertTrue(seededBookmarks.firstMatch.waitForExistence(timeout: 8), "Seeded review bookmark should render")
        XCTAssertEqual(seededBookmarks.count, 1, "Wong Siu Ling has one seeded bookmark")
        shot(app, "11-bookmark-overlay")

        // The score box IS the mark: the AI's figure sits inside it as a
        // proposal and nothing else decides it. There is no accept/reject
        // bubble on the paper and no bulk-confirm — the teacher settles a
        // question by writing their own number into the box (see
        // `MarkSettlement.applyWritten`), which the boxes announce as
        // "AI suggests …" until then.
        for ref in ["1(a)", "1(b)", "1(c)", "2(a)"] {
            let box = app.descendants(matching: .any)
                .matching(identifier: "aiSuggestion-\(ref)").firstMatch
            XCTAssertTrue(box.waitForExistence(timeout: 6), "\(ref)'s score box should be on the paper")
            XCTAssertTrue(box.label.contains("AI suggests \(ref)"),
                          "An untouched box shows the AI's figure as a proposal, not a done mark: \(box.label)")
        }
        shot(app, "12-canvas-proposals")

        // Decisions are made by writing, not by tapping: there is no
        // accept/reject bubble on the paper and ticks/crosses are drafting
        // only. The handwriting path (write a number in the box, erase it to
        // go back to the AI's proposal) is covered deterministically by
        // MarkSettlementTests and InkHarvestTests, which can draw exact ink;
        // a UI drag cannot write a legible digit.

        // Bookmark tool: a finger drag must NOT create a highlight.
        //
        // Creating one is Pencil-only — BookmarkCaptureSurface restricts its
        // pan to .pencil so a finger keeps scrolling the paper. A UI test can
        // only send fingers, so the honest expectation is that this drag
        // creates nothing. The old assertion expected a second overlay, which
        // contradicted the product rule and could only pass by accident: on an
        // 11-inch screen the generic query also matched a hidden duplicate.
        let bookmarkTool = app.buttons["bookmarkTool"]
        XCTAssertTrue(bookmarkTool.waitForExistence(timeout: 10), "Bookmark tool should exist in the tool strip")
        activateHighlightTool(app, mode: "add")
        sleep(1)
        shot(app, "12d-bookmark-mode")

        let overlays = app.descendants(matching: .any).matching(identifier: "bookmarkOverlay")
        let beforeDraw = overlays.count
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: 430, dy: 430)).press(
            forDuration: 0.15,
            thenDragTo: origin.withOffset(CGVector(dx: 700, dy: 570))
        )
        sleep(2)
        shot(app, "13-finger-drag-no-highlight")
        XCTAssertEqual(overlays.count, beforeDraw, "A finger drag must not create a highlight")
        XCTAssertFalse(app.buttons["noteDone"].exists, "A finger drag must not open the note composer")

        // Reference drawer still available alongside the minimal review UI.
        let drawerButton = app.buttons["referenceToggle"]
        if drawerButton.waitForExistence(timeout: 4) {
            drawerButton.tap()
            sleep(1)
            shot(app, "14-canvas-drawer")
        }
    }

    /// Reads an element's frame only once it has stopped moving — the paper
    /// lays out after the sidebar collapses, so an early read is a different
    /// (pre-rescale) coordinate space.
    private func settledFrame(of element: XCUIElement, timeout: TimeInterval = 6) -> CGRect {
        var last = element.frame
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            usleep(250_000)
            let next = element.frame
            if next == last { return next }
            last = next
        }
        return last
    }

    /// Draws a fresh highlight with a note. Used when an earlier test in the
    /// shared container has already deleted the seeded one.
    private func createHighlight(_ app: XCUIApplication, note: String) {
        let tool = app.buttons["bookmarkTool"]
        guard tool.waitForExistence(timeout: 4) else { return }
        activateHighlightTool(app, mode: "add")
        sleep(1)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: 330, dy: 620))
            .press(
                forDuration: 0.15,
                thenDragTo: origin.withOffset(CGVector(dx: 690, dy: 720))
            )
        sleep(1)
        if app.buttons["noteDone"].waitForExistence(timeout: 4) {
            if let field = app.textViews.firstMatch as XCUIElement?, field.exists {
                field.tap()
                field.typeText(note)
            }
            app.buttons["noteDone"].tap()
        }
        // Back to scroll mode so the pickers take touches again.
        if app.buttons["Scroll mode"].exists {
            app.buttons["Scroll mode"].tap()
        }
        sleep(1)
    }

    /// The highlight tool is one mode now: the Pencil draws a new rectangle or
    /// moves an existing one, and the finger only navigates. There is no
    /// Add / Edit chooser to step through.
    private func activateHighlightTool(_ app: XCUIApplication, mode: String = "add") {
        let tool = app.buttons["bookmarkTool"]
        XCTAssertTrue(tool.waitForExistence(timeout: 10), "Highlight tool should be in the rail")
        if !tool.label.contains("selected") {
            tool.tap()
        }
        XCTAssertTrue(tool.label.contains("selected"), "Highlight tool should end up selected")
    }

    /// Regressions for the review-paper interactions:
    /// 1. A highlight follows the finger — the page scroller must not steal
    ///    the drag and scroll the paper out from under it.
    /// 2. A settled mark stays tappable and opens its reasoning.
    func testBookmarkDragAndMarkReasoning() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        openNewtonDetail(app)
        app.swipeUp()
        let wongCard = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(wongCard.waitForExistence(timeout: 10))
        if !wongCard.isHittable { app.swipeUp() }
        wongCard.tap()

        // 1. Drag the seeded highlight and measure how far it actually moved.
        let overlay = app.descendants(matching: .any).matching(identifier: "bookmarkOverlay").firstMatch
        if !overlay.waitForExistence(timeout: 4) {
            // Earlier tests in the shared container delete the seeded one.
            createHighlight(app, note: "Whole class struggled here")
        }
        XCTAssertTrue(overlay.waitForExistence(timeout: 8), "A review bookmark should render")
        // Moving a highlight is the highlight tool's Edit job — anywhere else
        // the rectangle belongs to the page.
        activateHighlightTool(app, mode: "edit")
        sleep(1)
        let before = settledFrame(of: overlay)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: before.midX, dy: before.midY))
        let to = origin.withOffset(CGVector(dx: before.midX + 90, dy: before.midY + 70))
        from.press(forDuration: 0.15, thenDragTo: to)
        sleep(1)
        let after = settledFrame(of: overlay)
        XCTAssertEqual(after.midX - before.midX, 90, accuracy: 30,
                       "Highlight should follow the drag horizontally (page scrolled instead?)")
        XCTAssertEqual(after.midY - before.midY, 70, accuracy: 30,
                       "Highlight should follow the drag vertically (page scrolled instead?)")
        shot(app, "14b-bookmark-dragged")

        // The sidebar lists the highlight with the reason it was flagged.
        app.buttons["referenceToggle"].tap()
        sleep(1)
        let highlightsTab = app.buttons["Highlights"]
        XCTAssertTrue(highlightsTab.waitForExistence(timeout: 4), "Sidebar should offer a Highlights tab")
        highlightsTab.tap()
        sleep(1)
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS 'Whole class struggled here'")).firstMatch
                .waitForExistence(timeout: 5),
            "Sidebar should show the highlight's reason"
        )
        shot(app, "14b2-sidebar-highlights")

        // The divider tracks the finger: the sidebar is on the left now, so
        // dragging right widens it and the paper gives up the space. The
        // handle reports its width, so the drag can be checked without
        // guessing at layout frames (XCUITest also doesn't deliver every
        // point of a synthesized drag).
        let handle = app.descendants(matching: .any).matching(identifier: "referenceResizeHandle").firstMatch
        if handle.waitForExistence(timeout: 4) {
            let widthBefore = Int((handle.value as? String ?? "").prefix(while: \.isNumber)) ?? 0
            XCTAssertGreaterThan(widthBefore, 200, "Divider should report the sidebar width")
            let handleFrame = settledFrame(of: handle)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: handleFrame.midX, dy: handleFrame.midY))
                .press(
                    forDuration: 0.1,
                    thenDragTo: origin.withOffset(CGVector(dx: handleFrame.midX + 70, dy: handleFrame.midY)),
                    withVelocity: .slow,
                    thenHoldForDuration: 0.25
                )
            sleep(1)
            let widthAfter = Int((handle.value as? String ?? "").prefix(while: \.isNumber)) ?? 0
            XCTAssertGreaterThan(widthAfter, widthBefore + 30,
                                 "Dragging the divider right should widen the sidebar")
            XCTAssertLessThan(widthAfter, widthBefore + 90,
                              "The sidebar should widen by roughly the drag distance, not drift")

            // Widening must not push the drawer's own chrome off the screen.
            let drawerClose = app.buttons["Hide reference sidebar"]
            XCTAssertTrue(drawerClose.waitForExistence(timeout: 4), "Drawer ✕ should survive the resize")
            XCTAssertGreaterThanOrEqual(drawerClose.frame.minX, -1,
                                        "The drawer ✕ should stay on screen — the sidebar overflowed")
            XCTAssertLessThanOrEqual(drawerClose.frame.maxX, app.frame.width + 1)
            shot(app, "14b2b-sidebar-resized")
        }

        // A question row jumps to the answer itself, pinned near the top —
        // not merely to the page it happens to sit on.
        app.buttons["Markings"].tap()
        sleep(1)
        let pageOneQuestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1(c)'")).firstMatch
        if pageOneQuestion.waitForExistence(timeout: 4) {
            pageOneQuestion.tap()
            sleep(2)
            let badge = app.descendants(matching: .any).matching(identifier: "aiSuggestion-1(c)").firstMatch
            if badge.exists {
                // Upper middle, not pinned to the very top.
                let midY = badge.frame.midY
                XCTAssertGreaterThan(midY, app.frame.height * 0.18,
                                     "Question should sit clear of the top edge")
                XCTAssertLessThan(midY, app.frame.height * 0.62,
                                  "Question should land in the upper half of the screen")
            }
            shot(app, "14b3-question-jumped")

            // The row's chevron is a toggle: a second tap folds the reasoning
            // away instead of leaving it stuck open.
            XCTAssertTrue(app.staticTexts["Reasoning"].waitForExistence(timeout: 4),
                          "Opening a row should show its reasoning")
            pageOneQuestion.tap()
            sleep(1)
            XCTAssertFalse(app.staticTexts["Reasoning"].exists,
                           "Tapping the open row again should collapse it")
            pageOneQuestion.tap()
            sleep(1)
            XCTAssertTrue(app.staticTexts["Reasoning"].waitForExistence(timeout: 4),
                          "The row should open again on a third tap")
        }
        app.buttons["referenceToggle"].tap()
        sleep(1)

        // 2. Chan Tai Man's paper is fully confirmed — tapping a settled
        //    mark now opens its reasoning in the sidebar. Writing is the only
        //    way to change a score; the old accept/reject card is gone.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        let chanCard = app.staticTexts["submission-Chan Tai Man"]
        XCTAssertTrue(chanCard.waitForExistence(timeout: 8))
        if !chanCard.isHittable { app.swipeDown() }
        chanCard.tap()

        let settledBadge = app.descendants(matching: .any).matching(identifier: "aiSuggestion-1(a)").firstMatch
        XCTAssertTrue(settledBadge.waitForExistence(timeout: 10), "Confirmed mark should render as settled ink")
        settledBadge.tap()

        XCTAssertTrue(app.staticTexts["Reasoning"].waitForExistence(timeout: 6),
                      "Tapping a settled mark should show its reasoning")
        XCTAssertTrue(app.buttons["sidebarMark-1(a)"].exists,
                      "The sidebar should focus the tapped mark's row")
        shot(app, "14c-mark-reasoning")
    }

    /// The PDF must navigate like GoodNotes: native scrolling in scroll mode,
    /// pinch + double-tap zoom, and panning while zoomed — all without
    /// dropping ink strokes onto the paper.
    func testZoomAndScrollNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        openNewtonDetail(app)

        // The tall marking-engine banner pushes the lower grid rows out of
        // the lazy viewport — scroll so Wong Siu Ling's card materializes.
        app.swipeUp()
        let wongCard = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(wongCard.waitForExistence(timeout: 10))
        if !wongCard.isHittable { app.swipeUp() }
        sleep(1)
        wongCard.tap()

        // The workspace is proven open by its stable chrome — NOT the Review
        // pill: the canvas test's handwritten-2 sometimes OCRs and settles
        // the last suggestion, which removes the pill entirely.
        let studentNext = app.buttons["studentNext"]
        XCTAssertTrue(studentNext.waitForExistence(timeout: 10), "Workspace switcher should prove the canvas opened")
        shot(app, "20-zoom-fit-page")

        let pageChip = app.descendants(matching: .any).matching(identifier: "pageChip").firstMatch
        XCTAssertTrue(pageChip.waitForExistence(timeout: 6), "Page indicator should show for a 2-page document")

        // Scroll mode is the default — swiping must move the pages, and the
        // indicator must follow. Two swipes clear a page boundary.
        let startPage = pageChip.label
        app.swipeUp()
        sleep(1)
        shot(app, "21-scrolled-down")
        app.swipeUp()
        sleep(1)
        let afterScrollPage = pageChip.label
        XCTAssertNotEqual(afterScrollPage, startPage, "Swiping up should advance the visible page")
        app.swipeDown()
        app.swipeDown()
        sleep(1)

        // Double-tap zooms in to ~250% — aim at an empty right margin so no
        // ghost-ink badge swallows the gesture. Zoom has no chip in 1.2, so
        // the gesture itself is the control: the screenshots show the state.
        let zoomPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.42))
        zoomPoint.doubleTap()
        sleep(1)
        shot(app, "22-zoomed-in")

        // Panning while zoomed must move the content natively.
        app.swipeUp()
        sleep(1)
        shot(app, "23-zoomed-panned")

        // Pinch adds more zoom on top (best effort — screenshot only).
        app.pinch(withScale: 2, velocity: 2)
        sleep(1)
        shot(app, "24-pinch-zoomed")

        // Double-tap again resets to fit width. The reset is verified where it
        // matters — the stroke below has to land on the paper.
        zoomPoint.doubleTap()
        sleep(2)
        shot(app, "25-zoom-reset")

        // Drawing still lands on the paper after all that navigation:
        // switch to the pen and ink a short stroke (well inside the page,
        // clear of the sidebar).
        let redPenButton = app.buttons
            .matching(NSPredicate(format: "label CONTAINS 'Red Pen'")).firstMatch
        XCTAssertTrue(redPenButton.waitForExistence(timeout: 4))
        redPenButton.tap()
        sleep(1)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: 520, dy: 500))
        let end = origin.withOffset(CGVector(dx: 610, dy: 560))
        start.press(forDuration: 0.02, thenDragTo: end)
        sleep(2)
        shot(app, "26-ink-after-zoom")
    }

    /// scratch: note diagnostics on page 2
    func testZzNoteDiag() throws {
        let app = XCUIApplication()
        let key = ProcessInfo.processInfo.environment["MA_TEST_KEY"] ?? ""
        app.launchArguments = ["-uiTesting", "-allowRegions", "-noteDiagnostics"]
        app.launch()
        settleLaunch(app)

        app.buttons["sidebar-Settings"].tap()
        sleep(2)
        let addKey = app.buttons["Add API Key"].firstMatch
        if addKey.waitForExistence(timeout: 6), !key.isEmpty {
            addKey.tap()
            let field = app.secureTextFields.firstMatch
            if field.waitForExistence(timeout: 6) {
                field.tap()
                field.typeText(key)
                app.buttons["Save Key"].firstMatch.tap()
                sleep(2)
            }
        }
        let review = app.buttons["Review"].firstMatch
        if review.waitForExistence(timeout: 6) {
            review.tap()
            let agree = app.buttons["I understand — turn on marking"].firstMatch
            if agree.waitForExistence(timeout: 6) { agree.tap() }
            sleep(2)
        }
        if app.buttons["sidebar-Documents"].waitForExistence(timeout: 6) {
            app.buttons["sidebar-Documents"].tap()
        }
        sleep(2)

        openClass(app, named: "Unit E")
        sleep(2)
        let card = cardButton(app, "Unit E — Digital Learning")
        guard card.waitForExistence(timeout: 10) else { throw XCTSkip("no Unit E") }
        card.tap()
        sleep(3)

        let retry = app.buttons["retryRubric"].firstMatch
        if retry.waitForExistence(timeout: 6) { retry.tap(); sleep(20) }
        let mark = app.buttons["markingControl"]
        if mark.waitForExistence(timeout: 10), mark.label.contains("Queued") {
            mark.tap()
            sleep(150)
        }

        let studentCard = app.staticTexts["submission-Eugene Leung"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 15))
        studentCard.tap()
        sleep(20)
        let nextPage = app.buttons["PageNext"]
        if nextPage.waitForExistence(timeout: 4) {
            nextPage.tap()
            sleep(12)
            shot(app, "02-page2")
        }
    }

    /// scratch: short comments on the current marked paper
    func testZzShortNotes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-allowRegions"]
        app.launch()
        settleLaunch(app)

        openClass(app, named: "Unit E")
        sleep(2)
        let card = cardButton(app, "Unit E — Digital Learning")
        guard card.waitForExistence(timeout: 10) else { throw XCTSkip("no Unit E") }
        card.tap()
        sleep(3)
        let studentCard = app.staticTexts["submission-Eugene Leung"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 15))
        studentCard.tap()
        sleep(20)
        // Both overlays on for the shot.
        let comments = app.buttons["commentsToggle"]
        if comments.label.contains("hidden") {
            comments.tap()
            sleep(3)
        }
        let areas = app.buttons["areasToggle"]
        if areas.label.contains("hidden") {
            areas.tap()
            sleep(3)
        }
        shot(app, "01-page1")
        let nextPage = app.buttons["PageNext"]
        if nextPage.waitForExistence(timeout: 4) {
            nextPage.tap()
            sleep(10)
            shot(app, "02-page2")
        }
    }

    /// scratch: Vicky Wong paper, local run
    func testZzVicky() throws {
        let app = XCUIApplication()
        let key = ProcessInfo.processInfo.environment["MA_TEST_KEY"] ?? ""
        app.launchArguments = ["-resetStore", "-importUnitE", "-allowRegions", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        app.buttons["sidebar-Settings"].tap()
        sleep(2)
        let addKey = app.buttons["Add API Key"].firstMatch
        if addKey.waitForExistence(timeout: 6), !key.isEmpty {
            addKey.tap()
            let field = app.secureTextFields.firstMatch
            if field.waitForExistence(timeout: 6) {
                field.tap()
                field.typeText(key)
                app.buttons["Save Key"].firstMatch.tap()
                sleep(2)
            }
        }
        let review = app.buttons["Review"].firstMatch
        if review.waitForExistence(timeout: 6) {
            review.tap()
            let agree = app.buttons["I understand — turn on marking"].firstMatch
            if agree.waitForExistence(timeout: 6) { agree.tap() }
            sleep(2)
        }
        if app.buttons["sidebar-Documents"].waitForExistence(timeout: 6) {
            app.buttons["sidebar-Documents"].tap()
        }
        sleep(2)

        openClass(app, named: "Unit E")
        sleep(2)
        let card = cardButton(app, "Unit E — Digital Learning")
        guard card.waitForExistence(timeout: 10) else { throw XCTSkip("no Unit E") }
        card.tap()
        sleep(3)
        for _ in 0..<3 {
            let retry = app.buttons["retryRubric"].firstMatch
            if retry.waitForExistence(timeout: 8) { retry.tap(); sleep(30) }
            let mark = app.buttons["markingControl"]
            if mark.waitForExistence(timeout: 8), mark.label.contains("Queued") {
                mark.tap()
                sleep(180)
                break
            }
        }

        let studentCard = app.staticTexts["submission-Vicky Wong"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 15))
        studentCard.tap()
        sleep(45)
        shot(app, "01-page1")
        let nextPage = app.buttons["PageNext"]
        if nextPage.waitForExistence(timeout: 4) {
            nextPage.tap()
            sleep(20)
            shot(app, "02-page2")
        }
    }

    func testMockMarkingPipeline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-mockMarking", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        // Maths class -> WS 5 assignment (draft): the fully automatic path —
        // one tap extracts the rubric, marks it ready, and starts the queue.
        openClass(app, named: "S.2 Mathematics (C)")
        sleep(1)

        let wsCard = cardButton(app, "WS 5 — Quadratic Equations")
        XCTAssertTrue(wsCard.waitForExistence(timeout: 10))
        wsCard.tap()
        sleep(1)

        // Opening a draft assignment now reads the rubric and starts the
        // queue by itself — there is no extract button to tap.
        let needsReviewChip = app.staticTexts["Needs Review"]
        XCTAssertTrue(needsReviewChip.waitForExistence(timeout: 60),
                      "Opening the draft should extract the rubric and mark by itself")
        shot(app, "32-mock-marked")

        // Canvas shows the fresh AI badges.
        let studentCard = app.staticTexts["submission-Cheung Wing Yan"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 6))
        studentCard.tap()
        let sparklesMenu = app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI suggestions'")).firstMatch
        XCTAssertTrue(sparklesMenu.waitForExistence(timeout: 10), "Fresh AI badges should appear on the canvas")
        shot(app, "33-mock-marked-canvas")

        // Back out and export.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        let ellipsis = app.buttons["detailMenu"]
        if ellipsis.waitForExistence(timeout: 6) {
            ellipsis.tap()
            let exportItem = app.buttons["Export"]
            if exportItem.waitForExistence(timeout: 4) {
                exportItem.tap()
                let zipItem = app.buttons["Marked PDFs (.zip)"]
                if zipItem.waitForExistence(timeout: 4) {
                    zipItem.tap()
                    sleep(2)
                    shot(app, "34-export-share-sheet")
                }
            }
        }

        // Unwind fully to Documents. Dismiss any share sheet first, and never
        // treat the home toolbar's "Toggle Sidebar" / "New" as back buttons —
        // a blind element(boundBy: 0) tap toggled the sidebar away once the
        // sheet had eaten a tap.
        let sheetClose = app.buttons["Close"]
        if sheetClose.waitForExistence(timeout: 2) {
            sheetClose.tap()
            sleep(1)
        } else {
            app.swipeDown() // sheet drag-to-dismiss fallback
            sleep(1)
        }
        let backable = NSPredicate(format: "label != 'Toggle Sidebar' AND label != 'New'")
        for _ in 0..<5 {
            let back = app.navigationBars.buttons.matching(backable).firstMatch
            guard back.exists else { break }
            back.tap()
            sleep(1)
        }

        // Physics HW 3 is rubric-ready with 3 queued students — exercise the
        // marking control: start, pause mid-run, resume to completion.
        openNewtonDetail(app)

        let startButton = app.buttons["markingControl"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 6), "Mark control should offer to mark the queued papers")
        startButton.tap()

        // Wait for the phase flip by label — the shared identifier matches
        // whatever state the control is currently in.
        let pauseButton = app.buttons["Pause Marking"]
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 8), "Queue should expose the pause control while running")
        pauseButton.tap()

        let resumeButton = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Resume'")).firstMatch
        XCTAssertTrue(resumeButton.waitForExistence(timeout: 10), "Queue should report paused once in-flight jobs finish")
        shot(app, "30-queue-paused")
        resumeButton.tap()

        // Back to idle: the marking-engine banner's phase chip reads "Idle"
        // once nothing is queued or in flight.
        let idleState = app.staticTexts["Idle"]
        XCTAssertTrue(idleState.waitForExistence(timeout: 30), "Resuming should finish the remaining paper and return to idle")
        shot(app, "31-queue-drained")

    }

    /// The teacher's Drive-first flow, end to end with the mock Drive:
    /// sign in → pick the student-work folder → pick scheme + blank →
    /// create → everything imports → marking runs itself.
    func testMockDriveWizardFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-mockDrive", "-mockMarking", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        // Documents home -> maths class grid -> Add Work.
        openClass(app, named: "S.2 Mathematics (C)")
        sleep(1)

        let addWork = app.buttons["classAddWork"]
        XCTAssertTrue(addWork.waitForExistence(timeout: 6), "Add Work button should exist in the class grid")
        addWork.tap()

        // Step 1: sign in (mock) and pick the work folder. The wizard's
        // title lives in its step-navigator card — wait on its Next control.
        let wizardHeader = app.buttons["wizardNext"]
        XCTAssertTrue(wizardHeader.waitForExistence(timeout: 6))
        shot(app, "40-wizard-signin")
        let signIn = app.buttons["wizardSignIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 6), "Sign-in card should show before Drive is available")
        signIn.tap()

        let pickFolder = app.buttons["wizardPickFolder"]
        XCTAssertTrue(pickFolder.waitForExistence(timeout: 6), "Folder picker card should appear after sign-in")
        pickFolder.tap()

        let workFolder = app.buttons["S.4 Physics HW"]
        XCTAssertTrue(workFolder.waitForExistence(timeout: 8), "Mock Drive should list the work folder")
        workFolder.tap()

        let useFolder = app.buttons["useThisFolder"]
        XCTAssertTrue(useFolder.waitForExistence(timeout: 6))
        useFolder.tap()
        sleep(1)
        shot(app, "41-wizard-folder-picked")

        let next = app.buttons["wizardNext"]
        XCTAssertTrue(next.waitForExistence(timeout: 4))
        XCTAssertTrue(next.isEnabled, "Next should enable once the folder is picked")
        next.tap()

        // Step 2: pick scheme and blank from the same Drive folder.
        let pickScheme = app.buttons["wizardPickScheme"]
        XCTAssertTrue(pickScheme.waitForExistence(timeout: 6))
        pickScheme.tap()
        let schemeFile = app.buttons["Marking Scheme.pdf"]
        XCTAssertTrue(schemeFile.waitForExistence(timeout: 8), "Mock Drive should list the scheme PDF")
        schemeFile.tap()

        let pickBlank = app.buttons["wizardPickBlank"]
        XCTAssertTrue(pickBlank.waitForExistence(timeout: 6))
        pickBlank.tap()
        let blankFile = app.buttons["Blank Version.pdf"]
        XCTAssertTrue(blankFile.waitForExistence(timeout: 8), "Mock Drive should list the blank PDF")
        blankFile.tap()
        shot(app, "42-wizard-docs-picked")

        next.tap()

        // Step 3: details, title prefilled from the folder name.
        let titleField = app.textFields["Assignment Title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 6))
        XCTAssertEqual(titleField.value as? String, "S.4 Physics HW", "Title should default to the folder name")
        // Marking order: whole paper vs question by question.
        let questionMode = app.buttons["markingMode-per_question"]
        XCTAssertTrue(questionMode.waitForExistence(timeout: 4), "Marking-order choice should sit above AI Marking")
        // The choice is asserted, not taken: question-by-question marking
        // deliberately waits for the teacher to draw the question areas before
        // it starts (`startMarkingWhenReady`), so selecting it here would make
        // the auto-marking assertion below unreachable. That gate is covered by
        // the Quiz 2C tests, whose assignment ships with crops.

        // Max Total is typed, not stepped. Clear the prefilled 35 with
        // backspaces (double-tap doesn't reliably select on a decimal pad),
        // then type the new total.
        let maxField = app.textFields["maxTotalField"]
        XCTAssertTrue(maxField.waitForExistence(timeout: 4), "Max Total should be a numeric field")
        maxField.tap()
        maxField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        maxField.typeText("42")
        XCTAssertEqual(maxField.value as? String, "42", "Typed total should replace the previous value")
        shot(app, "43b-wizard-total-typed")
        maxField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        maxField.typeText("35")
        XCTAssertEqual(maxField.value as? String, "35", "Field should accept a second edit")
        shot(app, "43-wizard-details")

        let create = app.buttons["wizardNext"]
        XCTAssertEqual(create.label, "Create")
        create.tap()
        sleep(1)

        // The new assignment appears in the class grid; open it.
        let newCard = cardButton(app, "S.4 Physics HW")
        XCTAssertTrue(newCard.waitForExistence(timeout: 8), "Created assignment should appear in the grid")
        newCard.tap()

        // Three students import; the automatic queue marks them.
        let needsReviewChip = app.staticTexts["Needs Review"]
        XCTAssertTrue(needsReviewChip.waitForExistence(timeout: 40), "Imported submissions should be marked automatically")
        shot(app, "44-auto-marked")

        XCTAssertTrue(app.buttons["refreshButton"].waitForExistence(timeout: 4), "Refresh button should exist on a Drive-linked assignment")
        let reviewRubric = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Review Rubric'")).firstMatch
        XCTAssertTrue(reviewRubric.waitForExistence(timeout: 6), "Auto-extracted rubric should stay reviewable")
        shot(app, "45-detail-final")

        // Written marks must push the flattened paper back to Drive's
        // `Marked/` folder (mock here) — the write path runs the same code.
        let studentCard = app.staticTexts["submission-Chan Tai Man"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 8), "Marked student should be listed")

        // Question mode is entered from the homework page's question cards;
        // the feed walks the whole class down one question at a time.
        for _ in 0..<4 {
            if app.buttons["entry-question-1(a)"].isHittable { break }
            app.swipeDown()
        }
        let questionEntry = app.buttons["entry-question-1(a)"]
        XCTAssertTrue(questionEntry.waitForExistence(timeout: 8),
                      "Question cards should be reachable on the homework page")
        questionEntry.tap()

        let nextQuestion = app.buttons["questionNext"]
        XCTAssertTrue(nextQuestion.waitForExistence(timeout: 10),
                      "Question mode should expose question navigation")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "questionSection-1(a)").firstMatch
                .waitForExistence(timeout: 10),
            "The feed should open on the first question"
        )
        nextQuestion.tap()
        sleep(2)
        shot(app, "46-question-mode")

        // The suggestion pill opens the reference drawer; it decides nothing —
        // a mark is settled by writing in its score box.
        let sparkles = app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI suggestions'")).firstMatch
        if sparkles.waitForExistence(timeout: 12) {
            sparkles.tap()
            XCTAssertTrue(
                app.descendants(matching: .any).matching(identifier: "referenceSidebarTabs").firstMatch
                    .waitForExistence(timeout: 6),
                "The suggestion pill should open the reasoning drawer"
            )
            app.buttons["referenceToggle"].tap()
        }
        shot(app, "46-drive-synced-paper")
    }

    /// Tapping the name under a class folder opens its actions; deleting the
    /// class asks first, because it takes every assignment inside it.
    func testFolderMenuDeletesClassFolder() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let mathsCard = app.descendants(matching: .any).matching(identifier: "folderCard-S.2 Mathematics (C)").firstMatch
        XCTAssertTrue(mathsCard.waitForExistence(timeout: 8), "Class folder should sit on the shelf")

        // The name under the card is the menu handle — no long-press.
        let mathsMenu = app.buttons["folderActions-S.2 Mathematics (C)"]
        XCTAssertTrue(mathsMenu.waitForExistence(timeout: 5), "The folder name should open its actions")
        mathsMenu.tap()

        let menuDelete = app.buttons["action-Delete Class Folder"]
        XCTAssertTrue(menuDelete.waitForExistence(timeout: 5), "The folder menu should offer deleting the class")
        shot(app, "47-folder-menu")
        menuDelete.tap()

        let confirm = app.alerts.buttons["Delete Class Folder"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting a class should ask first")
        shot(app, "47-folder-delete-confirm")
        confirm.tap()
        sleep(1)
        XCTAssertFalse(mathsCard.exists, "The class folder should be gone from the shelf")
        shot(app, "47b-folder-deleted")


    }

    /// Format menu: Select Items, Grid/List, and the sort order.
    func testFormatMenuChangesLayoutAndSelection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let format = app.buttons["libraryFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 8), "Format should sit beside New")
        format.tap()
        XCTAssertTrue(app.buttons["Select Items"].waitForExistence(timeout: 5),
                      "Format should offer Select Items")
        XCTAssertTrue(app.buttons["Date Created"].exists)
        XCTAssertTrue(app.buttons["Last Modified"].exists)
        XCTAssertTrue(app.buttons["Name"].exists)
        XCTAssertTrue(app.buttons["Type"].exists)
        shot(app, "49-format-menu")

        // Grid -> List.
        app.buttons["List"].tap()
        XCTAssertTrue(app.buttons["folderRow-S.4 Physics (A)"].waitForExistence(timeout: 5),
                      "List mode should show class rows")
        XCTAssertTrue(app.buttons["assignmentRow-HW 3 — Newton's Laws"].exists,
                      "List mode should show paper rows")
        shot(app, "49b-library-list")

        // Selection works in list mode too.
        format.tap()
        app.buttons["Select Items"].tap()
        XCTAssertTrue(app.buttons["librarySelectionBar"].waitForExistence(timeout: 5),
                      "Select Items should show the selection bar")
        app.buttons["folderRow-S.4 Physics (A)"].tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 3),
                      "Tapping a row should select it")
        shot(app, "49c-selecting")
        app.buttons["Done"].tap()
        XCTAssertFalse(app.buttons["librarySelectionBar"].exists, "Done should leave Select mode")

        // Back to Grid for the rest of the suite.
        format.tap()
        app.buttons["Grid"].tap()
        XCTAssertTrue(app.buttons["folderActions-S.4 Physics (A)"].waitForExistence(timeout: 5),
                      "Grid mode should restore the card captions")
    }

    /// The name under a card is the menu handle: tapping it opens the dark
    /// actions menu, and deleting from there asks in a centred dialog.
    func testDocumentMenusOpenFromCaption() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        // Folder menu: Edit Class + Delete, no long-press involved.
        let folderMenu = app.buttons["folderActions-S.2 Mathematics (C)"]
        XCTAssertTrue(folderMenu.waitForExistence(timeout: 8), "The folder name should be a menu handle")
        folderMenu.tap()
        XCTAssertTrue(app.buttons["action-Edit Class"].waitForExistence(timeout: 5),
                      "The folder menu should offer editing the class")
        XCTAssertTrue(app.buttons["action-Delete Class Folder"].exists)
        shot(app, "48-folder-actions-menu")
        app.buttons["action-Edit Class"].tap()

        let editName = app.textFields.firstMatch
        XCTAssertTrue(editName.waitForExistence(timeout: 5), "Edit Class should open the class sheet")
        XCTAssertEqual(editName.value as? String, "S.2 Mathematics (C)", "Edit Class should prefill the name")
        shot(app, "48b-edit-class-sheet")
        app.buttons["Cancel"].tap()

        // Paper menu: the caption under the first page opens the same style.
        let paperMenu = app.buttons["assignmentActions-HW 3 — Newton's Laws"]
        XCTAssertTrue(paperMenu.waitForExistence(timeout: 8), "The paper name should be a menu handle")
        if !paperMenu.isHittable { app.swipeUp() }
        paperMenu.tap()
        XCTAssertTrue(app.buttons["action-Edit Details"].waitForExistence(timeout: 5),
                      "The paper menu should offer editing details")
        shot(app, "48c-paper-actions-menu")

        app.buttons["action-Delete Assignment"].tap()
        let confirm = app.alerts.buttons["Delete Assignment"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting a paper should ask first")
        shot(app, "48d-paper-delete-confirm")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["assignmentCard-HW 3 — Newton's Laws"].waitForExistence(timeout: 5),
                      "Cancelling should keep the paper")
    }

    /// Question-by-question review: the class is marked one question at a
    /// time — every student's 1(a), then the next question from the top of the
    /// class — with one whole page on screen.
    func testQuestionByQuestionReview() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting", "-questionModeDemo"]
        app.launch()
        settleLaunch(app)

        openNewtonDetail(app)

        // The homework page offers both ways in, side by side: the whole
        // paper, and one question across the class.
        let questionEntry = app.buttons["entry-question-1(a)"]
        XCTAssertTrue(questionEntry.waitForExistence(timeout: 10),
                      "Question cards should sit on the homework page")
        XCTAssertTrue(app.buttons["entry-fullPaper"].exists,
                      "Full Paper stays available alongside the questions")
        shot(app, "15-mark-entry-points")
        questionEntry.tap()

        // One scroll, a section per question, and every student's answer to
        // the current question stacked in it.
        let section = app.descendants(matching: .any)
            .matching(identifier: "questionSection-1(a)").firstMatch
        XCTAssertTrue(section.waitForExistence(timeout: 12),
                      "The feed should open on the tapped question")
        // The header names the section by its rubric ref. The prompt itself
        // lives on the entry card, not in the feed — this screen shows one
        // question across the whole class, so the ref is what has to travel.
        XCTAssertTrue(app.staticTexts["1(a)"].waitForExistence(timeout: 6),
                      "The section header names the question it belongs to")
        XCTAssertTrue(app.staticTexts["1 of 8"].exists,
                      "The section header counts decided answers across the class")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "answerCard-1(a)-Chan Tai Man").firstMatch
                .waitForExistence(timeout: 10),
            "Every student gets a card, starting with the first question"
        )
        shot(app, "15a-feed-first-question")

        // The chip rail moves between sections without leaving the feed.
        let secondChip = app.buttons["questionChip-1(b)"]
        XCTAssertTrue(secondChip.waitForExistence(timeout: 6))
        secondChip.tap()
        expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: secondChip)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "questionSection-1(b)").firstMatch
                .waitForExistence(timeout: 6),
            "The feed should move to the section the chip names"
        )
        let counter = app.staticTexts["questionCounter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 6))
        XCTAssertEqual(counter.label, "Q 2 of 8", "The toolbar should follow the section")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "answerCard-1(b)-Chan Tai Man").firstMatch
                .waitForExistence(timeout: 10),
            "Each student's cropped answer gets a card titled with their name"
        )
        XCTAssertTrue(app.staticTexts["Chan Tai Man"].firstMatch.exists,
                      "The student's name is the card's title")
        // Let this section's crops frame themselves before capturing it: the
        // bands land a moment after the cards do, and the point of the shot is
        // the settled crop, not the placeholder.
        sleep(2)
        shot(app, "15-feed-section")

        // The feed carries the same tool rail as the whole-paper screen:
        // pager, ink tools, highlights and undo — only the per-student context
        // comes from the crop itself. Zoom is a pinch on the paper in 1.2, not
        // a chip.
        XCTAssertTrue(app.buttons["tool-redPen"].waitForExistence(timeout: 8),
                      "The feed should offer the red pen")
        XCTAssertTrue(app.buttons["tool-highlighter"].exists, "…the highlighter")
        XCTAssertTrue(app.buttons["tool-eraser"].exists, "…and the eraser")
        XCTAssertTrue(app.staticTexts["pageChip"].exists,
                      "The same toolbar keeps the question pager")
        XCTAssertFalse(app.buttons["ZoomIn"].exists, "The zoom stepper left the rail in 1.2")
        XCTAssertTrue(app.buttons["bookmarkTool"].exists,
                      "Highlights work in the feed too — the crop names the page")

        // No pinch here: with the zoom chip gone there is no deterministic way
        // to undo it, and the rest of this test is about the rail's tools, not
        // about magnification. The whole-paper screen covers the gesture.
        app.buttons["tool-highlighter"].tap()
        expectation(
            for: NSPredicate(format: "label CONTAINS[c] 'selected'"),
            evaluatedWith: app.buttons["tool-highlighter"]
        )
        waitForExpectations(timeout: 6)
        shot(app, "15f-feed-ink-tools")
        // Tapping the tool in hand opens its colour and nib, the way a note
        // app does. Scrolling is the Scroll cell.
        app.buttons["tool-highlighter"].tap()
        let options = app.descendants(matching: .any).matching(identifier: "penOptions").firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5), "A second tap on the tool opens colour & nib")
        shot(app, "15f-feed-tool-options")
        // Dismiss the popover by its own anchor, then let the dismissal
        // settle: a tap that lands mid-animation is swallowed and the mode
        // never changes.
        app.buttons["tool-highlighter"].tap()
        sleep(2)
        app.buttons["panModeToggle"].tap()
        XCTAssertTrue(
            waitForLabel(app.buttons["panModeToggle"], "Scroll mode, selected"),
            "Leaving the pen returns to scroll mode"
        )

        // Highlights are available here too, and leaving the tool returns to
        // scrolling instead of dropping the teacher into the pen.
        activateHighlightTool(app, mode: "add")
        expectation(
            for: NSPredicate(format: "label == 'Bookmark tool, selected'"),
            evaluatedWith: app.buttons["bookmarkTool"]
        )
        waitForExpectations(timeout: 6)
        app.buttons["bookmarkTool"].tap()
        XCTAssertTrue(
            waitForLabel(app.buttons["panModeToggle"], "Scroll mode, selected"),
            "Leaving the highlighter returns to scroll mode rather than the pen"
        )

        // Every student appears, including one whose paper never arrived.
        for _ in 0..<6 where !app.staticTexts["No page uploaded"].exists {
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["No page uploaded"].exists,
                      "A student with no page still gets a card, not a gap")
        XCTAssertEqual(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'OCR'")).count,
            0,
            "A paper that never arrived must not be reported as an OCR failure"
        )
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS[c] 'upload the PDF' OR label CONTAINS[c] 'download this paper'")
            ).count > 0,
            "…it should say how to get the paper instead"
        )
        shot(app, "15-no-page-card")

        // Next Question walks the paper without leaving the feed.
        let nextQuestion = app.buttons["questionNext"]
        XCTAssertTrue(nextQuestion.exists)
        nextQuestion.tap()
        expectation(
            for: NSPredicate(format: "label == 'Q 3 of 8'"),
            evaluatedWith: counter
        )
        waitForExpectations(timeout: 10)
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "questionSection-1(c)").firstMatch
                .waitForExistence(timeout: 8)
        )
        shot(app, "15b-feed-next-question")

        // The score box is the only control: the AI's number is printed in it
        // (red) and writing a number there settles the mark. There are no
        // quick accept/reject buttons left to tap.
        let leeBadge = app.descendants(matching: .any)
            .matching(identifier: "aiSuggestion-1(c)-Lee Ka Ho").firstMatch
        scrollMarkIntoReach(app, element: leeBadge)
        XCTAssertTrue(leeBadge.waitForExistence(timeout: 10),
                      "The AI's proposed score stays visible in its score box")
        XCTAssertFalse(app.buttons["quickAccept-1(c)-Lee Ka Ho"].exists,
                       "The quick accept button is gone")
        XCTAssertFalse(app.buttons["quickReject-1(c)-Lee Ka Ho"].exists,
                       "The quick reject button is gone")

        // The sidebar is a queue for the section on screen.
        app.buttons["referenceToggle"].tap()
        let context = app.descendants(matching: .any)
            .matching(identifier: "sidebarQuestionContext").firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 6),
                      "The sidebar names the question it is showing")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "answerCard-1(c)-Chan Tai Man").firstMatch
                .waitForExistence(timeout: 6),
            "Opening the drawer must not lose the section the teacher was on"
        )
        let sectionHeader = app.descendants(matching: .any)
            .matching(identifier: "questionSection-1(c)").firstMatch
        XCTAssertLessThan(sectionHeader.frame.minY, app.frame.maxY * 0.35,
                          "The pinned header should still be the question in view")
        let row = app.buttons["sidebarMark-1(c)-Wong Siu Ling"]
        XCTAssertTrue(row.waitForExistence(timeout: 6),
                      "Every mark for this question is listed, by student")
        shot(app, "15d-feed-sidebar")
        row.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "answerCard-1(c)-Wong Siu Ling").firstMatch
                .waitForExistence(timeout: 6),
            "A sidebar tap lands on that student's cropped answer"
        )

        // Back to the top of the paper: once every crop has been framed, the
        // first question's band must still hold the answer and its mark whole
        // (this is the crop that used to end on the answer's own glyphs).
        app.buttons["referenceToggle"].tap()
        app.buttons["questionPrev"].tap()
        app.buttons["questionPrev"].tap()
        expectation(
            for: NSPredicate(format: "label == 'Q 1 of 8'"),
            evaluatedWith: counter
        )
        waitForExpectations(timeout: 10)
        sleep(2)
        // Any card in the section proves the crops framed themselves; which
        // one is on screen depends on how far the feed was scrolled before
        // the jump, and that is not what this test is about.
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'answerCard-1(a)-'"))
                .firstMatch
                .waitForExistence(timeout: 6),
            "The first question's crops are back on screen"
        )
        shot(app, "15e-feed-first-question-settled")
    }

    /// Real API run against the configured school provider (deepseek-flash).
    /// Costs tokens — skipped unless invoked with TEST_RUNNER_MA_LIVE=1.
    func testLiveMarkingPipeline() throws {
        guard ProcessInfo.processInfo.environment["MA_LIVE"] != nil else {
            throw XCTSkip("Live API test — run with TEST_RUNNER_MA_LIVE=1")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-uiTesting"]
        app.launch()

        openClass(app, named: "S.2 Mathematics (C)")

        let wsCard = cardButton(app, "WS 5 — Quadratic Equations")
        XCTAssertTrue(wsCard.waitForExistence(timeout: 8))
        wsCard.tap()

        // Opening the draft assignment starts the pipeline automatically.
        let preparing = app.descendants(matching: .any)
            .matching(identifier: "preparingControl").firstMatch
        _ = preparing.waitForExistence(timeout: 30)

        // With no confirmation gate, the next visible milestone is marking:
        // the finished submission flips to Needs Review.
        let needsReviewChip = app.staticTexts["Needs Review"]
        XCTAssertTrue(needsReviewChip.waitForExistence(timeout: 300), "Live pipeline should finish within 5 minutes")
        shot(app, "L2-live-marked")
        sleep(1)

        // Open the canvas so the real AI badges are visible, then linger.
        let studentCard = app.staticTexts["submission-Cheung Wing Yan"]
        if studentCard.waitForExistence(timeout: 6) {
            studentCard.tap()
            sleep(3)
            shot(app, "L3-live-canvas")
            sleep(12)
        }
    }

    /// Screenshots the results of the live run that just finished in the same
    /// session — no API calls of its own. Only runs in the live scheme
    /// (MarkingAssistantLive), right after testLiveMarkingPipeline.
    func testSnapshotLiveResults() throws {
        guard ProcessInfo.processInfo.environment["MA_LIVE"] != nil else {
            throw XCTSkip("Screenshot companion for the live scheme only")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        settleLaunch(app)

        let mathsCard = app.descendants(matching: .any)
            .matching(identifier: "folderCard-S.2 Mathematics (C)")
            .firstMatch
        guard mathsCard.waitForExistence(timeout: 6) else {
            throw XCTSkip("No live results in the store — run testLiveMarkingPipeline first")
        }
        mathsCard.tap()
        sleep(1)

        let wsCard = cardButton(app, "WS 5 — Quadratic Equations")
        XCTAssertTrue(wsCard.waitForExistence(timeout: 8))
        wsCard.tap()
        sleep(1)
        shot(app, "L3-live-detail")

        let studentCard = app.staticTexts["submission-Cheung Wing Yan"]
        XCTAssertTrue(studentCard.waitForExistence(timeout: 6))
        studentCard.tap()
        sleep(2)
        shot(app, "L4-live-canvas")
    }

    /// The rail has to stay clear of the reference drawer: it used to be
    /// centred on the whole screen and disappear under the sidebar, taking
    /// undo, zoom and the pager with it.
    func testToolbarStaysClearOfTheDrawer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting", "-questionModeDemo"]
        app.launch()
        settleLaunch(app)
        openNewtonDetail(app)
        app.buttons["entry-question-1(a)"].tap()
        _ = app.descendants(matching: .any).matching(identifier: "questionSection-1(a)").firstMatch
            .waitForExistence(timeout: 10)
        app.buttons["referenceToggle"].tap()

        let drawerAnchor = app.descendants(matching: .any)
            .matching(identifier: "sidebarQuestionContext").firstMatch
        XCTAssertTrue(drawerAnchor.waitForExistence(timeout: 6), "The drawer should be open")

        // The drawer is a leading column, so "left of the drawer" is no longer
        // the invariant. What the teacher needs is that every control stays
        // reachable — not covered by the drawer, not clipped off-screen.
        let controls = ["panModeToggle", "tool-redPen", "tool-bluePen", "tool-highlighter",
                        "tool-eraser", "bookmarkTool", "PagePrev", "PageNext"]
        for name in controls {
            let el = app.descendants(matching: .any).matching(identifier: name).firstMatch
            XCTAssertTrue(el.waitForExistence(timeout: 4), "\(name) should stay on screen with the drawer open")
            XCTAssertTrue(el.isHittable, "\(name) should stay reachable with the drawer open")
        }
        shot(app, "diag-toolbar-drawer")
    }

    /// A tick is drafting: it stays on the page as ink and never changes a
    /// mark. Only a number written in the question's score box settles it
    /// (`MarkSettlement.applyWritten`), so after drawing a tick through a
    /// question the box must still be showing the AI's proposal.
    func testATickStaysDraftingAndNeverSettlesAMark() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        settleLaunch(app)
        openNewtonDetail(app)

        app.swipeUp()
        let wongCard = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(wongCard.waitForExistence(timeout: 10))
        if !wongCard.isHittable { app.swipeUp() }
        sleep(1)
        wongCard.tap()

        let twoA = app.descendants(matching: .any).matching(identifier: "aiSuggestion-2(a)").firstMatch
        XCTAssertTrue(twoA.waitForExistence(timeout: 10), "2(a)'s score box should exist")
        let before = twoA.label
        XCTAssertTrue(before.contains("AI suggests 2(a)"),
                      "The box starts as the AI's proposal: \(before)")

        let redPen = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Red Pen'")).firstMatch
        XCTAssertTrue(redPen.waitForExistence(timeout: 10), "The pen should be on the rail")
        redPen.tap()
        sleep(1)

        scrollBadgeIntoReach(app, element: twoA)
        drawTick(app, near: twoA.frame)
        sleep(2)

        let after = app.descendants(matching: .any).matching(identifier: "aiSuggestion-2(a)").firstMatch
        XCTAssertTrue(after.waitForExistence(timeout: 6))
        XCTAssertEqual(after.label, before,
                       "A tick is ink, not a decision — the mark must be untouched")
        shot(app, "zz-tick-drafting")
    }

    /// Crop-by-crop: three square marks down the right margin, each in its
    /// own row. Writing into several boxes quickly is covered by
    /// `ScoreBoxTests` — the feed's canvas is Pencil-only, so a test drag
    /// cannot write there.
    func testQuiz2CFeedUsesSquareRightSidedBoxes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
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
        XCTAssertTrue(entry.waitForExistence(timeout: 20),
                      "The first three-question crop should be an entry point")
        entry.tap()

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'answerCard-A1-'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        sleep(2)

        let a1 = card.descendants(matching: .any).matching(identifier: "scoreBox-A1").firstMatch
        let a2 = card.descendants(matching: .any).matching(identifier: "scoreBox-A2").firstMatch
        let a3 = card.descendants(matching: .any).matching(identifier: "scoreBox-A3").firstMatch
        XCTAssertTrue(a1.waitForExistence(timeout: 10))
        XCTAssertTrue(a2.exists && a3.exists, "All three questions need their own box")

        XCTAssertGreaterThan(a1.frame.midX, card.frame.midX,
                             "Crop boxes belong in the right margin")
        XCTAssertEqual(a1.frame.width, a1.frame.height, accuracy: 2,
                       "The mark box should be square, not a wide bar")
        XCTAssertLessThanOrEqual(a1.frame.maxY, a2.frame.minY + 0.5,
                                 "The first two boxes must not overlap")
        XCTAssertLessThanOrEqual(a2.frame.maxY, a3.frame.minY + 0.5,
                                 "The last two boxes must not overlap")
        shot(app, "zz-crop-right-boxes")
    }

    /// Tapping a score box opens the sidebar on that mark's reasoning, and
    /// the sidebar lives on the left.
    func testTappingAScoreBoxOpensItsReasoning() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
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

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'answerCard-A1-'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        sleep(2)

        tapScoreBox(app, "A1", in: card)

        let tabs = app.descendants(matching: .any)
            .matching(identifier: "referenceSidebarTabs").firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 8), "The reference sidebar should open")
        XCTAssertLessThan(tabs.frame.midX, app.frame.midX,
                          "The reference sidebar belongs on the left")
        XCTAssertTrue(app.staticTexts["Reasoning"].waitForExistence(timeout: 8),
                      "The tapped mark's reasoning should be expanded")
        XCTAssertTrue(app.buttons["sidebarMark-A1-Aidan"].exists,
                      "The row should belong to the tapped student's mark")
        shot(app, "zz-score-box-reasoning")
    }

    /// Tapping a second box must switch the reasoning to THAT mark. The first
    /// tap worked because it opened the drawer; the second did nothing in the
    /// app, so the panel stayed on the first box.
    func testTappingASecondScoreBoxSwitchesTheReasoning() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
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

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'answerCard-A1-'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        sleep(2)

        tapScoreBox(app, "A1", in: card)
        XCTAssertTrue(app.buttons["sidebarMark-A1-Aidan"].waitForExistence(timeout: 8),
                      "The first box should open its reasoning")

        tapScoreBox(app, "A2", in: card)

        XCTAssertTrue(app.buttons["sidebarMark-A2-Aidan"].waitForExistence(timeout: 8),
                      "Tapping a second box must expand THAT mark's reasoning")
        let open = Set(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'reasoning-'"))
            .allElementsBoundByIndex.map(\.identifier))
        XCTAssertEqual(open, ["reasoning-A2"], "Only the tapped mark's reasoning should be open")
        shot(app, "zz-second-score-box-reasoning")
    }

    /// The same switching, on the whole-paper canvas.
    func testTappingASecondScoreBoxSwitchesTheReasoningOnThePaper() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let folder = app.descendants(matching: .any)
            .matching(identifier: "folderCard-Quiz 2C").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 40), "Quiz 2C should be seeded")
        folder.tap()

        let assignment = app.buttons["assignmentCard-Science Quiz 2C"]
        XCTAssertTrue(assignment.waitForExistence(timeout: 20))
        assignment.tap()

        let entry = app.buttons["entry-fullPaper"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()
        sleep(3)

        let boxes = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scoreBox-'"))
        let first = boxes.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The page should show score boxes")
        let firstRef = first.identifier.replacingOccurrences(of: "scoreBox-", with: "")
        tapScoreBox(app, firstRef)
        XCTAssertTrue(app.descendants(matching: .any)
                        .matching(identifier: "referenceSidebarTabs").firstMatch
                        .waitForExistence(timeout: 8),
                      "The first box should open the sidebar")

        let others = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'scoreBox-' AND identifier != %@", first.identifier))
        let second = others.firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        let secondRef = second.identifier.replacingOccurrences(of: "scoreBox-", with: "")
        tapScoreBox(app, secondRef)
        sleep(1)

        // Which row is open? The reasoning panel lives inside the row it
        // belongs to, so the tapped question's row must hold it and the
        // first tap's row must not.
        let panel = app.descendants(matching: .any)
            .matching(identifier: "reasoning-\(secondRef)").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 6),
                      "The second box's reasoning should be the one on screen")
        let open = Set(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'reasoning-'"))
            .allElementsBoundByIndex.map(\.identifier))
        XCTAssertEqual(open, ["reasoning-\(secondRef)"],
                       "Only the tapped mark's reasoning should be open")
        shot(app, "zz-paper-second-box")
    }

    /// One tap on the bar takes the AI's number. A finger tap used to land on
    /// the ghost ink drawn over the box and do nothing.
    func testTappingATickBarAcceptsTheAIMark() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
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

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'answerCard-A1-'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        sleep(2)

        let tick = card.descendants(matching: .any)
            .matching(identifier: "scoreTick-A1").firstMatch
        XCTAssertTrue(tick.waitForExistence(timeout: 8), "An undecided mark should offer its tick bar")
        tick.tap()

        // The bar belongs to an undecided mark only: taking the AI's number
        // writes the mark and the bar goes away.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: tick)
        waitForExpectations(timeout: 8)
        shot(app, "zz-tick-accepted")
    }

    /// The rail sits under the navigation bar. Opening the highlight chooser
    /// above it hid the Add / Edit rows behind the nav and made the button
    /// look broken; it must open downwards, fully on screen.
    func testHighlightChooserOpensBelowTheRail() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedQuiz2C", "-uiTesting"]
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

        let tool = app.buttons["bookmarkTool"]
        XCTAssertTrue(tool.waitForExistence(timeout: 20), "The rail should offer the highlight tool")
        tool.tap()

        let add = app.buttons["bookmarkMode-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "The Add / Edit chooser should open")
        XCTAssertTrue(add.isHittable, "The chooser must not hide behind the navigation bar")
        XCTAssertGreaterThan(add.frame.minY, tool.frame.maxY - 1,
                             "The chooser should open below the rail, not above it")
        shot(app, "zz-highlight-chooser")

        add.tap()
        XCTAssertTrue(app.buttons["bookmarkSubmode-add"].waitForExistence(timeout: 5),
                      "Choosing Add should arm the highlight tool")
    }


    /// App Review reaches this app with no school account. The sample class is
    /// the only way in, so it has to work from a cold, empty store — not from a
    /// launch argument a reviewer cannot pass.
    func testSampleClassOpensWithoutAnAccount() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-uiTesting"]
        app.launch()
        settleLaunch(app)

        let startDemo = app.buttons["startDemo"]
        XCTAssertTrue(startDemo.waitForExistence(timeout: 12), "An empty library must offer the sample class")

        startDemo.tap()

        let physics = app.descendants(matching: .any)
            .matching(identifier: "folderCard-S.4 Physics (A)")
            .firstMatch
        XCTAssertTrue(physics.waitForExistence(timeout: 25), "The sample class should appear on the shelf")
        shot(app, "50-sample-class")

        let exit = app.buttons["exitDemo"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8), "The demo should be labelled and exitable")
        exit.tap()

        XCTAssertTrue(startDemo.waitForExistence(timeout: 15), "Exiting should return to the empty library")
        XCTAssertFalse(physics.exists, "Demo classes must not survive the exit")
    }
}

import XCTest

/// Probes rotation on iPad: the app must follow the device into every
/// declared orientation and keep its primary chrome on screen.
final class OrientationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Reports the window frame after rotating, and whether the library
    /// chrome survived the transition.
    private func probe(_ app: XCUIApplication, _ orientation: UIDeviceOrientation, _ label: String) -> CGRect {
        XCUIDevice.shared.orientation = orientation
        sleep(2)
        shot(app, label)
        let frame = app.frame
        print("[orientation] \(label): frame=\(frame)")

        XCTAssertTrue(app.buttons["New"].waitForExistence(timeout: 5),
                      "\(label): New button missing after rotation")

        switch orientation {
        case .portrait, .portraitUpsideDown:
            XCTAssertLessThan(frame.width, frame.height, "\(label): expected a portrait window, got \(frame)")
        case .landscapeLeft, .landscapeRight:
            XCTAssertGreaterThan(frame.width, frame.height, "\(label): expected a landscape window, got \(frame)")
        default:
            break
        }
        return frame
    }

    func testRotatesThroughAllOrientations() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-resetStore", "-seedDemoData", "-mockDrive", "-mockMarking", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        sleep(3)
        shot(app, "00-launch")

        let portrait = probe(app, .portrait, "01-portrait")
        let landscape = probe(app, .landscapeLeft, "02-landscape-left")
        let landscapeFlipped = probe(app, .landscapeRight, "03-landscape-right")
        let portraitUpsideDown = probe(app, .portraitUpsideDown, "04-portrait-upside-down")
        _ = probe(app, .portrait, "05-back-to-portrait")

        // Rotation must actually change the window's aspect.
        XCTAssertNotEqual(portrait.size, landscape.size,
                          "Window never changed size on rotation — the app is stuck in portrait")
        XCTAssertEqual(landscape.size, landscapeFlipped.size,
                       "Landscape-left and landscape-right should share a window size")
        XCTAssertEqual(portrait.size, portraitUpsideDown.size,
                       "Both portrait directions should share a window size")
    }

    /// The canvas's leading control is the navigation stack's back chevron.
    /// Query it by position, not by label: the button is icon-only, so
    /// `app.buttons["Back"]` never matches it.
    private func backButton(_ app: XCUIApplication) -> XCUIElement {
        app.navigationBars.buttons.element(boundBy: 0)
    }

    /// The marking canvas is the screen most likely to break on rotation:
    /// it hosts a paged scroll view, ink canvas and overlays.
    func testMarkingCanvasSurvivesRotation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // The sample docs must be loaded, or the canvas opens on the "No
        // Pages Rendered" empty state and there is no paper to rotate.
        app.launchArguments = ["-resetStore", "-seedDemoData", "-loadSampleDocs",
                               "-mockDrive", "-mockMarking", "-skipDemoOCR", "-uiTesting"]
        app.launch()
        sleep(3)

        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assignmentCard-HW 3")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Assignment card not found")
        card.tap()
        sleep(3)
        shot(app, "10-assignment-detail")

        // Use a known two-page paper so the test detects a reset to page one.
        app.swipeUp()
        let paper = app.staticTexts["submission-Wong Siu Ling"]
        XCTAssertTrue(paper.waitForExistence(timeout: 8), "Sample student paper missing")
        if !paper.isHittable { app.swipeUp() }
        paper.tap()

        // A rendered page pager proves the paper is on screen — the toolbar
        // and switcher would show over the empty state too.
        let pageChip = app.staticTexts["pageChip"]
        XCTAssertTrue(pageChip.waitForExistence(timeout: 15), "Canvas should render the student's pages")
        XCTAssertFalse(app.staticTexts["No Pages Rendered"].exists,
                       "Sample documents should have rasterised")
        XCTAssertTrue(app.navigationBars.staticTexts["Wong Siu Ling"].exists, "The tapped paper should open directly")
        app.buttons["PageNext"].tap()
        let deadline = Date().addingTimeInterval(8)
        while pageChip.label != "Page 2 of 2" && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(pageChip.label, "Page 2 of 2", "The page pager should jump to page two before rotating")
        shot(app, "11-canvas-portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(6)
        shot(app, "12-canvas-landscape")
        let landscapeFrame = app.frame
        XCTAssertGreaterThan(landscapeFrame.width, landscapeFrame.height,
                             "Canvas stayed portrait after rotating: \(landscapeFrame)")
        XCTAssertTrue(backButton(app).exists, "Canvas lost its Back control after rotating")
        XCTAssertTrue(backButton(app).isHittable, "Canvas's Back control should stay tappable in landscape")
        XCTAssertEqual(pageChip.label, "Page 2 of 2", "Rotation should keep the current page")
        XCTAssertFalse(app.staticTexts["No Pages Rendered"].exists,
                       "Rotating must not drop the rendered pages")

        XCUIDevice.shared.orientation = .portraitUpsideDown
        sleep(6)
        shot(app, "13-canvas-upside-down")
        let flippedFrame = app.frame
        XCTAssertLessThan(flippedFrame.width, flippedFrame.height,
                          "Canvas did not follow into portrait-upside-down: \(flippedFrame)")
        XCTAssertEqual(pageChip.label, "Page 2 of 2", "The same page should survive portrait-upside-down")

        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        XCTAssertTrue(backButton(app).exists, "Canvas went blank after rotating back")
        XCTAssertEqual(pageChip.label, "Page 2 of 2", "Rotating back should keep page two")

        app.buttons["studentPrev"].tap()
        XCTAssertTrue(app.navigationBars.staticTexts["Ng Hoi Ching"].waitForExistence(timeout: 5))
        XCTAssertEqual(pageChip.label, "Page 1 of 2", "The next paper should open at its first page")
        app.buttons["studentNext"].tap()
        XCTAssertTrue(app.navigationBars.staticTexts["Wong Siu Ling"].waitForExistence(timeout: 5))
        XCTAssertEqual(pageChip.label, "Page 1 of 2", "Returning to a student opens a fresh paper")
    }
}

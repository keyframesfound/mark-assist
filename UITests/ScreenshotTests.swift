import XCTest

/// Captures the screens used for App Store Connect.
///
/// Navigation is by accessibility identifier, never by coordinate: the flows in
/// LibraryFlowUITests encode an 11-inch geometry and correctly fail on a
/// 13-inch simulator, which is the size App Store Connect asks for. This is a
/// capture harness, not an assertion suite — it photographs whatever it can
/// reach and reports what it got.
final class ScreenshotTests: XCTestCase {
    private var captured: [String] = []

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        captured.append(name)
    }

    private func tapIfPresent(_ element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        element.tap()
        return true
    }

    func testAppStoreScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-resetStore", "-seedDemoData", "-loadSampleDocs",
            "-mockDrive", "-mockMarking", "-skipDemoOCR", "-uiTesting",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        // Rasterising sample pages runs behind the shelf.
        Thread.sleep(forTimeInterval: 8)

        shot(app, "01-documents")

        let physics = app.descendants(matching: .any)
            .matching(identifier: "folderCard-S.4 Physics (A)")
            .firstMatch
        guard tapIfPresent(physics) else { return XCTFail("No class card to open") }
        Thread.sleep(forTimeInterval: 2)
        shot(app, "02-class-grid")

        let assignment = app.buttons["assignmentCard-HW 3 — Newton's Laws"]
        guard tapIfPresent(assignment) else { return XCTFail("No assignment card to open") }
        Thread.sleep(forTimeInterval: 3)
        shot(app, "03-assignment")

        // The student cards are buttons wrapping a SubmissionCard label.
        let student = app.buttons.containing(.staticText, identifier: "Chan Tai Man").firstMatch
        if tapIfPresent(student, timeout: 10) {
            Thread.sleep(forTimeInterval: 4)
            shot(app, "04-marking-canvas")
        }

        XCTAssertGreaterThanOrEqual(captured.count, 3, "captured: \(captured)")
    }
}

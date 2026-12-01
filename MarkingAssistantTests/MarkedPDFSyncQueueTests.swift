import Foundation
import XCTest
@testable import MarkingAssistant

/// A mark written while its paper is uploading must still reach Drive, and an
/// unchanged paper must not be uploaded twice. Both used to be wrong: the
/// second request was dropped, and every pass re-rendered the PDF.
@MainActor
final class MarkedPDFSyncQueueTests: XCTestCase {

    func testFiveRapidMutationsCollapseIntoTwoUploads() async {
        let lane = MarkedPDFUploadScheduler()

        // The first request gets the lane and starts uploading.
        let first = lane.request()
        XCTAssertEqual(first, 1)
        XCTAssertTrue(lane.isUploading)

        // Four more arrive mid-upload. None may start a second upload…
        for _ in 0..<4 {
            XCTAssertNil(lane.request())
        }
        XCTAssertEqual(lane.latestVersion, 5)
        // …and version 1's render describes a paper that no longer exists.
        XCTAssertTrue(lane.isSuperseded(1))
        XCTAssertFalse(lane.isSuperseded(5))

        var uploaded: [Int] = []
        let succeeded = await MarkedPDFSyncService.drain(lane, from: first!) { version in
            uploaded.append(version)
            return true
        }

        XCTAssertTrue(succeeded)
        // Exactly two: the one already running, and one follow-up carrying the
        // newest content — not five, and never zero.
        XCTAssertEqual(uploaded, [1, 5])
        XCTAssertFalse(lane.isUploading)
    }

    func testASettledPaperUploadsOnce() async {
        let lane = MarkedPDFUploadScheduler()
        let first = lane.request()

        var uploaded: [Int] = []
        _ = await MarkedPDFSyncService.drain(lane, from: first!) { version in
            uploaded.append(version)
            return true
        }

        XCTAssertEqual(uploaded, [1])
    }

    func testAnIdenticalPaperIsNotUploadedAgain() {
        let submission = Submission(
            studentName: "Chan Tai Man",
            originalFilename: "Chan Tai Man.pdf",
            localPdfRelativePath: "papers/Chan Tai Man.pdf"
        )
        let data = Data("flattened paper".utf8)

        XCTAssertTrue(MarkedPDFSyncService.shouldUpload(data, for: submission))

        submission.lastUploadedPDFHash = MarkedPDFHash.sha256(data)

        XCTAssertFalse(MarkedPDFSyncService.shouldUpload(data, for: submission))
        XCTAssertTrue(
            MarkedPDFSyncService.shouldUpload(Data("changed".utf8), for: submission)
        )
    }

    func testTheHashIsASha256Digest() {
        XCTAssertEqual(
            MarkedPDFHash.sha256(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }
}

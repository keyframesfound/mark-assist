import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// A note is a comment attached to writing, not a floating card. These tests
/// hold the engine to the page: nothing on the student's ink, nothing on a
/// neighbour note, and a leader line only when the note had to move away.
final class NotePlacementEngineTests: XCTestCase {
    private func request(
        _ id: String,
        _ text: String,
        target: NormalizedRect,
        verdict: GradingVerdict = .partial
    ) -> NotePlacementEngine.Request {
        NotePlacementEngine.Request(
            id: id,
            text: text,
            verdict: verdict,
            targetHighlightRect: target
        )
    }

    func testDensePageNotesCoverNoStudentInk() {
        // Ink everywhere except a strip in the right margin, where the note
        // must find its seat.
        let ink = LayoutFixture.grid(
            inkEverywhereExcept: NormalizedRect(x: 0.69, y: 0, width: 0.19, height: 1)
        )
        let request = request(
            "Q1",
            "Needs a clearer method.",
            target: NormalizedRect(x: 0.60, y: 0.30, width: 0.10, height: 0.05)
        )

        let notes = NotePlacementEngine.resolve(
            requests: [request],
            ink: ink,
            occupied: [],
            pageIndex: 0
        )

        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(ink.inkFraction(in: notes[0].rect), 0, "a note never sits on writing")
        XCTAssertGreaterThan(notes[0].rect.width, 0)
        XCTAssertGreaterThan(notes[0].rect.height, 0)
    }

    func testNotesDoNotOverlapEachOther() {
        let requests = [
            request("Q1", "First note.", target: NormalizedRect(x: 0.20, y: 0.20, width: 0.10, height: 0.03)),
            request("Q2", "Second note.", target: NormalizedRect(x: 0.20, y: 0.50, width: 0.10, height: 0.03)),
            request("Q3", "Third note.", target: NormalizedRect(x: 0.20, y: 0.75, width: 0.10, height: 0.03)),
        ]

        let notes = NotePlacementEngine.resolve(
            requests: requests,
            ink: LayoutFixture.grid(),
            occupied: [],
            pageIndex: 0
        )

        XCTAssertEqual(notes.count, 3)
        for i in notes.indices {
            for j in notes.indices where j > i {
                XCTAssertFalse(
                    notes[i].rect.intersects(notes[j].rect),
                    "notes \(notes[i].id) and \(notes[j].id) overlap"
                )
            }
        }
    }

    func testNotesAvoidOccupiedRects() {
        let occupied = NormalizedRect(x: 0.30, y: 0.20, width: 0.20, height: 0.06)

        let notes = NotePlacementEngine.resolve(
            requests: [
                request("Q1", "Note.", target: NormalizedRect(x: 0.30, y: 0.30, width: 0.10, height: 0.03)),
            ],
            ink: LayoutFixture.grid(),
            occupied: [occupied],
            pageIndex: 0
        )

        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(notes[0].rect.intersects(occupied))
    }

    func testNotesArePlacedInTargetTopToBottomOrder() {
        let requests = [
            request("Q2", "Lower.", target: NormalizedRect(x: 0.2, y: 0.70, width: 0.1, height: 0.03)),
            request("Q1", "Upper.", target: NormalizedRect(x: 0.2, y: 0.20, width: 0.1, height: 0.03)),
        ]

        let notes = NotePlacementEngine.resolve(
            requests: requests,
            ink: LayoutFixture.grid(),
            occupied: [],
            pageIndex: 0
        )

        XCTAssertEqual(notes.map(\.id), ["Q1", "Q2"])
    }

    func testLeaderAppearsOnlyBeyondTheDistanceThreshold() {
        let target = NormalizedRect(x: 0.50, y: 0.50, width: 0.02, height: 0.02)
        let near = NormalizedRect(x: 0.505, y: 0.50, width: 0.02, height: 0.02)
        let far = NormalizedRect(x: 0.55, y: 0.50, width: 0.02, height: 0.02)

        XCTAssertLessThanOrEqual(near.distance(to: target), NotePlacementEngine.leaderThreshold)
        XCTAssertNil(NotePlacementEngine.leaderEndpoints(target: target, note: near))
        XCTAssertGreaterThan(far.distance(to: target), NotePlacementEngine.leaderThreshold)
        let leader = NotePlacementEngine.leaderEndpoints(target: target, note: far)
        XCTAssertNotNil(leader?.start)
        XCTAssertNotNil(leader?.end)
    }

    func testEachResolvedNoteCarriesALeaderOnlyWhenItMoved() {
        let target = NormalizedRect(x: 0.20, y: 0.40, width: 0.10, height: 0.03)
        let notes = NotePlacementEngine.resolve(
            requests: [request("Q1", "A note long enough to need a line.", target: target)],
            ink: LayoutFixture.grid(),
            occupied: [],
            pageIndex: 0
        )

        XCTAssertEqual(notes.count, 1)
        // "Moved" is measured by the empty space between the two boxes, not by
        // their centres: a wide note parked beside a wide answer has distant
        // centres and nothing to bridge.
        let moved = NotePlacementEngine.gapDistance(notes[0].rect, target)
            > NotePlacementEngine.leaderThreshold
        XCTAssertEqual(notes[0].leaderStart != nil, moved)
        XCTAssertEqual(notes[0].leaderEnd != nil, moved)
    }

    func testSizeGrowsWithTextButStaysWithinBounds() {
        let short = NotePlacementEngine.sizeFor(text: "Ok")
        let long = NotePlacementEngine.sizeFor(text: String(repeating: "word ", count: 80))

        XCTAssertGreaterThanOrEqual(short.width, 0.14)
        XCTAssertLessThanOrEqual(long.width, 0.24)
        XCTAssertGreaterThan(long.width, short.width)
        XCTAssertGreaterThan(long.height, short.height)
        XCTAssertLessThanOrEqual(long.height, 0.26)
    }

    func testSameInputProducesTheSameLayout() {
        let requests = [
            request("Q1", "First.", target: NormalizedRect(x: 0.2, y: 0.2, width: 0.1, height: 0.03)),
            request("Q2", "Second.", target: NormalizedRect(x: 0.2, y: 0.5, width: 0.1, height: 0.03)),
        ]
        let ink = LayoutFixture.grid(
            printed: [NormalizedRect(x: 0.1, y: 0.1, width: 0.6, height: 0.02)]
        )

        let first = NotePlacementEngine.resolve(requests: requests, ink: ink, occupied: [], pageIndex: 0)
        let second = NotePlacementEngine.resolve(
            requests: requests.reversed(),
            ink: ink,
            occupied: [],
            pageIndex: 0
        )

        XCTAssertEqual(first, second)
    }
}

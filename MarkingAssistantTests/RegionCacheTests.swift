import XCTest
@testable import MarkingAssistant

/// The region cache is what both marking screens frame their crops from, so a
/// stale entry is not a slow load — it is a mark in the wrong column. These
/// pin the two ways an entry goes stale (a re-scanned page, a field that did
/// not exist when the file was written) and the per-page scoping that stops
/// the model answering about a question printed on another page.
final class RegionCacheTests: XCTestCase {
    private func region(_ ref: String) -> QuestionRegion {
        QuestionRegion(
            questionRef: ref,
            questionBox: NormalizedBox(x: 0.08, y: 0.10, w: 0.84, h: 0.04),
            answerBox: NormalizedBox(x: 0.10, y: 0.18, w: 0.55, h: 0.06)
        )
    }

    private func set(
        _ refs: [String] = ["1(a)"],
        fingerprint: String? = nil
    ) -> QuestionRegionSet {
        QuestionRegionSet(
            version: QuestionRegionSet.currentVersion,
            pageIndex: 0,
            refsSignature: QuestionRegionSet.signature(for: refs),
            regions: refs.map(region),
            imageFingerprint: fingerprint
        )
    }

    private func block(_ text: String, x: Double = 0.08, y: Double = 0.2) -> OCRTextBlock {
        OCRTextBlock(text: text, x: x, y: y, width: 0.5, height: 0.02)
    }

    // MARK: - Image fingerprint

    func testFingerprintFollowsThePixels() {
        let first = QuestionRegionSet.fingerprint(of: Data("page-1".utf8))
        let same = QuestionRegionSet.fingerprint(of: Data("page-1".utf8))
        let rescanned = QuestionRegionSet.fingerprint(of: Data("page-1-rescanned".utf8))

        XCTAssertEqual(first, same, "The same bytes must produce the same fingerprint")
        XCTAssertNotEqual(first, rescanned, "A re-scan must invalidate the cache")
        XCTAssertEqual(first.count, 64, "SHA-256 hex is 64 characters")
    }

    func testStoredSetOnlyMatchesItsOwnPixels() {
        let fingerprint = QuestionRegionSet.fingerprint(of: Data("page-1".utf8))
        let stored = set(fingerprint: fingerprint)

        XCTAssertTrue(stored.isCurrent(for: fingerprint))
        XCTAssertFalse(
            stored.isCurrent(for: QuestionRegionSet.fingerprint(of: Data("page-1-rescanned".utf8))),
            "A re-scanned page must not read the previous scan's boxes"
        )
        XCTAssertFalse(stored.isCurrent(for: nil), "No fingerprint on the page is no match")
    }

    /// A file written before the field existed must decode and then be read as
    /// a miss. It used to be enough for it to decode; a crash on the first open
    /// after an update is the failure this guards.
    func testLegacyFileWithoutFingerprintDecodesAsAMiss() throws {
        let legacy = """
        {"version":2,"pageIndex":0,"refsSignature":"1(a)","regions":[]}
        """
        let decoded = try JSONDecoder().decode(
            QuestionRegionSet.self,
            from: Data(legacy.utf8)
        )

        XCTAssertEqual(decoded.version, QuestionRegionSet.currentVersion)
        XCTAssertNil(decoded.imageFingerprint)
        XCTAssertFalse(
            decoded.isCurrent(for: QuestionRegionSet.fingerprint(of: Data("page-1".utf8))),
            "An old file cannot prove it came from these pixels"
        )
        // And a set written by this build still carries the field.
        let encoded = try JSONEncoder().encode(
            set(fingerprint: QuestionRegionSet.fingerprint(of: Data("page-1".utf8)))
        )
        let redecoded = try JSONDecoder().decode(QuestionRegionSet.self, from: encoded)
        XCTAssertEqual(redecoded.imageFingerprint, set(fingerprint: QuestionRegionSet.fingerprint(of: Data("page-1".utf8))).imageFingerprint)
    }

    // MARK: - Per-page scope

    func testAPageIsAskedOnlyAboutItsOwnQuestions() {
        let refs = ["1(a)", "1(b)", "2(a)", "3"]
        let pages = ["1(a)": 0, "1(b)": 0, "2(a)": 1, "3": 1]

        XCTAssertEqual(
            PageRegionScope.refs(refs, on: 0, pageIndexByRef: pages),
            ["1(a)", "1(b)"]
        )
        XCTAssertEqual(
            PageRegionScope.refs(refs, on: 1, pageIndexByRef: pages),
            ["2(a)", "3"]
        )
        XCTAssertEqual(PageRegionScope.refs(refs, on: 2, pageIndexByRef: pages), [])
    }

    func testARegionThePageNeverPrintsIsDropped() {
        let regions = ["1(a)": region("1(a)"), "2(b)": region("2(b)")]
        let blocks = [block("1(a) A 4.0 kg block rests on a table.")]

        let kept = PageRegionScope.printed(regions, on: blocks)

        XCTAssertNotNil(kept["1(a)"], "Its own line is on the page")
        XCTAssertNil(kept["2(b)"], "A question printed on another page cannot be framed here")
    }

    /// Nothing recognised is not nothing printed: an unscanned page keeps the
    /// only geometry there is rather than falling back to a guessed band.
    func testAPageWithNoRecognisedTextKeepsItsRegions() {
        let regions = ["1(a)": region("1(a)"), "2(b)": region("2(b)")]

        XCTAssertEqual(PageRegionScope.printed(regions, on: []), regions)
    }
}

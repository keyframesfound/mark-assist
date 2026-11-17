import XCTest
@testable import MarkingAssistant

/// A highlight drawn on a feed crop has to land on the same part of the
/// student's page it was drawn over. These pin the crop → page mapping down.
final class CropBandBookmarkTests: XCTestCase {
    private let band = CropBand(top: 0.2, bottom: 0.4)
    private let crop = CGSize(width: 800, height: 200)

    func testCropRectMapsIntoTheBandsSliceOfThePage() {
        let rect = band.pageRect(
            forCropRect: CGRect(x: 80, y: 40, width: 400, height: 60),
            cropSize: crop
        )

        XCTAssertEqual(rect.origin.x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(rect.origin.y, 0.24, accuracy: 0.0001, "A fifth of the way into a 0.2-tall band")
        XCTAssertEqual(rect.width, 0.5, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 0.06, accuracy: 0.0001, "Three tenths of a 0.2-tall band")
    }

    func testTheWholeCropIsTheWholeBand() {
        let rect = band.pageRect(
            forCropRect: CGRect(origin: .zero, size: crop),
            cropSize: crop
        )

        XCTAssertEqual(rect.origin.y, 0.2, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 0.2, accuracy: 0.0001)
    }

    func testARectIsClampedToTheCrop() {
        let rect = band.pageRect(
            forCropRect: CGRect(x: -40, y: -20, width: 1000, height: 400),
            cropSize: crop
        )

        XCTAssertEqual(rect.origin.x, 0, accuracy: 0.0001)
        XCTAssertEqual(rect.origin.y, 0.2, accuracy: 0.0001)
        XCTAssertEqual(rect.width, 1, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 0.2, accuracy: 0.0001)
    }

    func testOnlyHighlightsCrossingTheBandAreShown() {
        XCTAssertTrue(band.intersects(originY: 0.21, rectHeight: 0.02))
        XCTAssertTrue(band.intersects(originY: 0.19, rectHeight: 0.02), "A highlight starting inside the band counts")
        XCTAssertTrue(band.intersects(originY: 0.19, rectHeight: 0.05), "…and one crossing the top edge")
        XCTAssertFalse(band.intersects(originY: 0.42, rectHeight: 0.03), "Below the crop")
        XCTAssertFalse(band.intersects(originY: 0.1, rectHeight: 0.05), "Above the crop")
    }
}

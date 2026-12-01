import CoreGraphics
import CryptoKit
import Foundation

/// A rectangle in page-normalized coordinates (0…1, top-left origin).
struct NormalizedBox: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }

    /// A box the model can plausibly have found on a page. Anything outside
    /// the page, degenerate, or covering most of it is a bad answer and falls
    /// back to the on-device geometry.
    var isPlausible: Bool {
        x >= -0.01 && y >= -0.01 && w > 0.01 && h > 0.005
            && x + w <= 1.01 && y + h <= 1.01 && w <= 0.98 && h <= 0.98
    }

    func clamped() -> NormalizedBox {
        let nx = min(max(x, 0), 0.999)
        let ny = min(max(y, 0), 0.999)
        return NormalizedBox(
            x: nx,
            y: ny,
            w: min(max(w, 0.001), 1 - nx),
            h: min(max(h, 0.001), 1 - ny)
        )
    }
}

/// One question's printed area and the student's answer area on a page.
struct QuestionRegion: Codable, Equatable, Identifiable {
    var questionRef: String
    var questionBox: NormalizedBox
    var answerBox: NormalizedBox

    var id: String { questionRef }

    var isPlausible: Bool {
        questionBox.isPlausible && answerBox.isPlausible
    }
}

/// Cached detection for one page. `refsSignature` invalidates the cache when
/// the rubric's question list changes; `imageFingerprint` invalidates it when
/// the page's pixels do.
struct QuestionRegionSet: Codable, Equatable {
    var version: Int
    var pageIndex: Int
    var refsSignature: String
    var regions: [QuestionRegion]
    /// Hex SHA-256 of the page JPEG this detection was made from.
    ///
    /// Version and refs alone left a re-scanned page serving the previous
    /// scan's boxes: same page id, new image, and a mark framed in the wrong
    /// column. Optional so a file written before this field existed decodes
    /// (to nil) and is read as a miss instead of crashing the open.
    var imageFingerprint: String?

    static let currentVersion = 2

    init(
        version: Int,
        pageIndex: Int,
        refsSignature: String,
        regions: [QuestionRegion],
        imageFingerprint: String? = nil
    ) {
        self.version = version
        self.pageIndex = pageIndex
        self.refsSignature = refsSignature
        self.regions = regions
        self.imageFingerprint = imageFingerprint
    }

    /// SHA-256 of the page's JPEG bytes.
    static func fingerprint(of imageData: Data) -> String {
        SHA256.hash(data: imageData)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// True only when this set was detected from the same pixels. A set with
    /// no fingerprint — a file older than the field — never matches.
    func isCurrent(for fingerprint: String?) -> Bool {
        guard let fingerprint, let imageFingerprint else { return false }
        return imageFingerprint == fingerprint
    }

    static func signature(for refs: [String]) -> String {
        // Order-insensitive: the whole-paper view, the feed and the anchor
        // pass can each ask with a different slice of the rubric, and a
        // reordered list must not miss the cache and pay for a new vision
        // pass. Sorting here is what makes one cached file serve them all.
        refs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .sorted()
            .joined(separator: "|")
    }

    func region(for ref: String) -> QuestionRegion? {
        regions.first { $0.questionRef == ref }
    }
}

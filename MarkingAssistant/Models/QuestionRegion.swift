import CoreGraphics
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
/// the rubric's question list changes.
struct QuestionRegionSet: Codable, Equatable {
    var version: Int
    var pageIndex: Int
    var refsSignature: String
    var regions: [QuestionRegion]

    static let currentVersion = 2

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

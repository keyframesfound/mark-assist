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
        questionBox.isPlausible
            && answerBox.isPlausible
            && answerBox.maxY > questionBox.minY - 0.02
    }

    /// Drops regions whose ref does not begin an OCR line on this page, and
    /// whose answer sits in a different column from its question. Without
    /// this, a hallucinated box for an off-page ref survives and later moves
    /// a mark into it. When OCR is empty (no text layer), everything passes.
    static func filterGrounded(
        _ regions: [QuestionRegion],
        ocrBlocks: [OCRTextBlock]
    ) -> [QuestionRegion] {
        guard !ocrBlocks.isEmpty else { return regions }
        let columns = PageColumns(ocrBlocks: ocrBlocks)
        let groundedRefs = Set(regions.filter { region in
            let variants = CropBandCalculator.refVariants(for: region.questionRef)
            return ocrBlocks.contains(where: {
                CropBandCalculator.matches($0.text, variants: variants)
            })
        }.map(\.questionRef))
        return regions.filter { region in
            // The column rule always holds: an answer in the other column is
            // the wrong question whatever the labels look like.
            if columns.gutter != nil,
               !columns.sharesColumn(region.questionBox, region.answerBox) {
                return false
            }
            // When none of the requested refs is printed the way the rubric
            // writes them ("a)" on the page vs "1(a)" in the scheme), the
            // grounding test cannot judge; keep the boxes rather than throw
            // away every row on the paper.
            return groundedRefs.isEmpty || groundedRefs.contains(region.questionRef)
        }
    }
}

/// Cached detection for one page. `refsSignature` invalidates the cache when
/// the rubric's question list changes.
struct QuestionRegionSet: Codable, Equatable {
    var version: Int
    var pageIndex: Int
    var refsSignature: String
    /// SHA-256 of the page JPEG the boxes were detected on. Nil in caches
    /// written before this field existed; those miss and are recomputed.
    var imageFingerprint: String? = nil
    var regions: [QuestionRegion]

    static let currentVersion = 2

    static func signature(for refs: [String]) -> String {
        refs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "|")
    }

    static func fingerprint(for imageData: Data) -> String {
        SHA256.hash(data: imageData).map { String(format: "%02x", $0) }.joined()
    }

    func region(for ref: String) -> QuestionRegion? {
        regions.first { $0.questionRef == ref }
    }
}

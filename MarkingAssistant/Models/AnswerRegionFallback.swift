import CoreGraphics
import Foundation

/// The last resort for an answer area: a box around where the AI placed the
/// mark, used when the vision pass returned nothing for a page.
///
/// The areas are the one thing a teacher cannot infer from the marks alone, so
/// a page whose detection failed used to show boxes with no outline at all and
/// no way to know why. The marking pass already tells us where each answer
/// ends — its anchor sits just past the handwriting — so a conservative box
/// around that anchor keeps the feature working while the detector is retried.
enum AnswerRegionFallback {
    /// How wide the answer is assumed to run. The anchor points *at* the
    /// answer — sometimes at its first word, sometimes at its last — so the
    /// box is centred on it rather than reaching out to one side. Reaching
    /// left of an anchor that sits on a word's first letter is what put a box
    /// over the printed question number on a paper written from the margin.
    static let width: Double = 0.14
    /// The handwriting's height around its own line. Kept to one line: the
    /// refiner grows it to the rest of the writing when the page has any.
    static let height: Double = 0.036

    static func region(for result: QuestionResult) -> QuestionRegion? {
        guard result.anchorX.isFinite, result.anchorY.isFinite,
              result.anchorX > 0, result.anchorY > 0
        else { return nil }
        let left = min(max(result.anchorX - width / 2, 0.02), 0.98 - width)
        let top = min(max(result.anchorY - height / 2, 0.01), 0.99 - height)
        let box = NormalizedBox(x: left, y: top, w: width, h: height)
        guard box.isPlausible else { return nil }
        return QuestionRegion(questionRef: result.questionRef, questionBox: box, answerBox: box)
    }

    /// Every question on the page that has an anchor.
    static func regions(for results: [QuestionResult]) -> [String: QuestionRegion] {
        var regions: [String: QuestionRegion] = [:]
        for result in results {
            guard let region = region(for: result) else { continue }
            if regions[result.questionRef] == nil {
                regions[result.questionRef] = region
            }
        }
        return regions
    }
}

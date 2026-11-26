import CoreGraphics
import Foundation

/// Where the AI's one-line note about a mark can sit on the paper without
/// covering anything the teacher or the student put there.
///
/// The note is a hint, not a control: it is tiny, slightly transparent, and
/// gets dropped rather than allowed to overlap printed text, a score box,
/// another note, or the page edge. Kept free of SwiftUI and UIKit so the
/// placement rules can be tested as arithmetic.
enum MarkLabelLayout {
    /// A note that placement accepted, in page-normalized coordinates
    /// (0…1, top-left) — the same space as `ScoreBox.rect`.
    struct Placement: Equatable {
        let frame: CGRect
        let text: String
    }

    // MARK: Text

    /// The note as it is drawn: one collapsed sentence, short enough to read
    /// at a glance beside a score box.
    ///
    /// The sidebar keeps the whole `aiFeedback`; this is only the ribbon on
    /// the page, so it takes the first sentence and caps it hard.
    static func shortened(
        _ text: String,
        maxWords: Int = 10,
        maxCharacters: Int = 64
    ) -> String {
        guard maxWords > 0, maxCharacters > 0 else { return "" }

        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }

        // First sentence. A terminator only ends the sentence when whitespace
        // (or the end) follows, so "2.5" keeps its decimal and "1(b)(i)"
        // keeps its brackets.
        var sentence = collapsed
        let characters = Array(collapsed)
        for index in characters.indices where ".!?".contains(characters[index]) {
            let endsHere = index == characters.count - 1
                || characters[index + 1].isWhitespace
            if endsHere {
                sentence = String(characters[...index])
                break
            }
        }
        sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return "" }

        var truncated = false
        var words = sentence.split(separator: " ").map(String.init)
        if words.count > maxWords {
            words = Array(words.prefix(maxWords))
            truncated = true
        }
        var result = words.joined(separator: " ")
        guard !result.isEmpty else { return "" }

        if result.count > maxCharacters {
            // The ellipsis counts against the cap.
            let limit = maxCharacters - 1
            var prefix = String(result.prefix(limit))
            // Cut at the word boundary only when the cap lands mid-word:
            // a chopped "understan…" reads as a typo, not a summary.
            if result.count > limit {
                let cut = result.index(result.startIndex, offsetBy: limit)
                if result[cut] != " ", let space = prefix.lastIndex(of: " ") {
                    prefix = String(prefix[..<space])
                }
            }
            result = prefix.trimmingCharacters(in: .whitespaces)
            truncated = true
        }

        return truncated ? result + "…" : result
    }

    // MARK: Placement

    /// Notes for every mark that has somewhere to go, keyed by question ref.
    ///
    /// Each note is tried in a fixed order — beside the box on the page-margin
    /// side, beside it on the other side, below, above — and the first frame
    /// that hits nothing is taken. Deterministic on the input's content, not
    /// its array order: the caller's page results arrive in no particular
    /// order, and the notes must not shuffle between redraws.
    static func placements(
        pageAspect: CGFloat,
        boxes: [ScoreBox],
        texts: [String: String],
        ocrBlocks: [OCRTextBlock],
        pageMargins: (left: CGFloat, right: CGFloat)
    ) -> [String: Placement] {
        guard !boxes.isEmpty, !texts.isEmpty else { return [:] }
        let aspect = max(pageAspect, 0.2)

        let inset: CGFloat = 0.01
        let pageBounds = CGRect(
            x: inset,
            y: inset,
            width: 1 - inset * 2,
            height: 1 - inset * 2
        )
        // The printed column, so a note does not run out over the margin the
        // score boxes live in. A note already outside it (beside a box) is
        // judged by the page edge instead.
        let contentLeft = min(max(pageMargins.left, inset), 0.5)
        let contentRight = 1 - min(max(pageMargins.right, inset), 0.5)
        let maxWidth = max(contentRight - contentLeft, 0.24)

        let boxObstacles = boxes.map {
            $0.rect.insetBy(dx: -0.004, dy: -0.004)
        }
        let ocrObstacles = ocrBlocks.map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                .insetBy(dx: -0.003, dy: -0.003)
        }

        var accepted: [CGRect] = []
        var result: [String: Placement] = [:]

        let ordered = boxes.sorted {
            $0.questionRef == $1.questionRef
                ? $0.rect.minY < $1.rect.minY
                : $0.questionRef < $1.questionRef
        }

        for box in ordered {
            guard let raw = texts[box.questionRef] else { continue }
            let text = shortened(raw)
            guard !text.isEmpty else { continue }

            let size = labelSize(for: text, pageAspect: aspect, maxWidth: maxWidth)
            for candidate in candidates(for: box.rect, size: size, pageBounds: pageBounds) {
                guard pageBounds.contains(candidate) else { continue }
                guard !boxObstacles.contains(where: { $0.intersects(candidate) }) else { continue }
                guard !ocrObstacles.contains(where: { $0.intersects(candidate) }) else { continue }
                guard !accepted.contains(where: { $0.intersects(candidate) }) else { continue }

                accepted.append(candidate.insetBy(dx: -0.003, dy: -0.003))
                result[box.questionRef] = Placement(frame: candidate, text: text)
                break
            }
        }
        return result
    }

    /// The page's printed column from its OCR lines, clamped to something
    /// sane. Cards and the full paper share it, so a note is measured against
    /// the same margins the score boxes were.
    static func pageMargins(for blocks: [OCRTextBlock]) -> (left: CGFloat, right: CGFloat) {
        guard !blocks.isEmpty else { return (0.06, 0.06) }
        let left = blocks.map(\.x).min() ?? 0.06
        let right = 1 - (blocks.map { $0.x + $0.width }.max() ?? 0.94)
        return (
            CGFloat(min(max(left, 0.01), 0.5)),
            CGFloat(min(max(right, 0.01), 0.5))
        )
    }

    /// A note's page-normalized box. Height follows the word count so a long
    /// sentence does not become a wall; width is estimated from characters
    /// (a medium-weight 11 pt face on an A4 sheet is about this wide per
    /// character) and clamped to the printed column.
    private static func labelSize(
        for text: String,
        pageAspect: CGFloat,
        maxWidth: CGFloat
    ) -> CGSize {
        let words = text.split(separator: " ").count
        let height: CGFloat = switch words {
        case ...1: 0.018
        case 2...4: 0.022
        case 5...8: 0.026
        default: 0.030
        }
        let estimated = CGFloat(text.count) * 0.24 * height * pageAspect
        let width = min(max(estimated, 0.06), maxWidth)
        return CGSize(width: width, height: height)
    }

    /// The places a note is allowed to try, in preference order. Positions
    /// that would leave the page are clamped back inside and then judged by
    /// the overlap rules — clamping can only move a candidate onto something,
    /// never invent a free spot.
    private static func candidates(
        for box: CGRect,
        size: CGSize,
        pageBounds: CGRect
    ) -> [CGRect] {
        let gap: CGFloat = 0.004
        let marginIsLeft = box.midX < 0.5
        let outsideX = marginIsLeft
            ? box.minX - gap - size.width
            : box.maxX + gap
        let oppositeX = marginIsLeft
            ? box.maxX + gap
            : box.minX - gap - size.width
        let centredY = box.midY - size.height / 2
        let belowY = box.maxY + gap
        let aboveY = box.minY - gap - size.height
        let centredX = box.midX - size.width / 2

        return [
            clamped(CGRect(x: outsideX, y: centredY, width: size.width, height: size.height), in: pageBounds),
            clamped(CGRect(x: oppositeX, y: centredY, width: size.width, height: size.height), in: pageBounds),
            clamped(CGRect(x: centredX, y: belowY, width: size.width, height: size.height), in: pageBounds),
            clamped(CGRect(x: centredX, y: aboveY, width: size.width, height: size.height), in: pageBounds),
        ].compactMap { $0 }
    }

    /// Slides a candidate inside the page. Nil when the note is wider than the
    /// page can hold at all — better no note than one hanging off the sheet.
    private static func clamped(_ rect: CGRect, in bounds: CGRect) -> CGRect? {
        guard bounds.width >= rect.width, bounds.height >= rect.height else { return nil }
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        let y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }
}

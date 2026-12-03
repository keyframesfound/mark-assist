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
        maxWords: Int = 40,
        maxCharacters: Int = 220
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

        // A cut that lands on a comma can end there instead of trailing off:
        // "Both sets complete: eye strain with anti-glare and wrist pain…"
        // reads better as "Both sets complete: eye strain with anti-glare,".
        if truncated,
           let comma = result.lastIndex(where: { $0 == "," || $0 == ";" || $0 == ":" }) {
            let head = String(result[..<comma])
            let kept = head.split(separator: " ").count
            if kept >= max(4, maxWords / 2) {
                var cleaned = head.trimmingCharacters(in: .whitespaces)
                if cleaned.hasSuffix(",") { cleaned.removeLast() }
                return cleaned
            }
        }

        return truncated ? result + "…" : result
    }

    // MARK: Placement

    static func feedbackPlacements(
        results: [QuestionResult],
        regions: [String: QuestionRegion],
        detected: [String: QuestionRegion],
        scoreBoxes: [ScoreBox],
        ocrBlocks: [OCRTextBlock],
        ink: PageInkMap?,
        pageAspect: CGFloat,
        band: ClosedRange<CGFloat>? = nil
    ) -> [String: Placement] {
        var texts: [String: String] = [:]
        var anchors: [String: CGPoint] = [:]
        var targets: [ScoreBox] = []
        for result in results {
            let ref = result.questionRef
            let answer = regions[ref]?.answerBox
            // An anchor fallback has preset dimensions. Use the mark rule
            // for eligibility when there is no usable detected answer.
            let detectedAnswer = detected[ref].flatMap {
                AnswerRegionRefiner.isUsable($0) ? $0.answerBox : nil
            }
            guard texts[ref] == nil,
                  wantsNote(maxMark: result.maxMark, region: detectedAnswer),
                  let target = answer.map({ ScoreBox(questionRef: ref, rect: $0.cgRect) })
                    ?? scoreBoxes.first(where: { $0.questionRef == ref })
            else { continue }
            let mark = AnswerRegionVerdict.of(result) == .undecided ? result.aiMark : result.finalMark
            let text = noteHeadline(result.aiFeedback, lost: result.maxMark > 0 && mark < result.maxMark - 0.001)
            guard !text.isEmpty else { continue }
            texts[ref] = text
            targets.append(target)
            anchors[ref] = answer.map { CGPoint(x: $0.maxX + 0.004, y: $0.midY) }
                ?? CGPoint(x: result.anchorX, y: result.anchorY)
        }
        guard !texts.isEmpty else { return [:] }

        let answerRects = regions.values.map { $0.answerBox.cgRect }
        let writingZones = answerRects.map { rect in
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 0.055)
        }
        var printed: [OCRTextBlock] = []
        var obstacles = scoreBoxes.map(\.rect) + answerRects
        for block in ocrBlocks {
            let rect = CGRect(x: block.x, y: block.y, width: block.width, height: block.height)
            let area = max(rect.width * rect.height, 0.0001)
            let belongsToAnswer = writingZones.contains { zone in
                let overlap = rect.intersection(zone)
                return !overlap.isNull && overlap.width * overlap.height > area * 0.2
            }
            if belongsToAnswer {
                obstacles.append(rect)
            } else {
                printed.append(block)
            }
        }

        return placements(
            pageAspect: pageAspect, boxes: targets, texts: texts, ocrBlocks: ocrBlocks,
            printedBlocks: printed, pageMargins: pageMargins(for: ocrBlocks), ink: ink,
            answerAnchors: anchors, band: band, obstacles: obstacles
        )
    }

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
        printedBlocks: [OCRTextBlock]? = nil,
        pageMargins: (left: CGFloat, right: CGFloat),
        ink: PageInkMap? = nil,
        answerAnchors: [String: CGPoint] = [:],
        band: ClosedRange<CGFloat>? = nil,
        obstacles: [CGRect] = []
    ) -> [String: Placement] {
        guard !boxes.isEmpty, !texts.isEmpty else { return [:] }
        let aspect = max(pageAspect, 0.2)

        let inset: CGFloat = 0.01
        let top = max(inset, band?.lowerBound ?? inset)
        let bottom = min(1 - inset, band?.upperBound ?? 1 - inset)
        guard bottom > top else { return [:] }
        let pageBounds = CGRect(
            x: inset,
            y: top,
            width: 1 - inset * 2,
            height: bottom - top
        )
        // The printed column, so a note does not run out over the margin the
        // score boxes live in. A note already outside it (beside a box) is
        // judged by the page edge instead.
        let contentLeft = min(max(pageMargins.left, inset), 0.5)
        let contentRight = 1 - min(max(pageMargins.right, inset), 0.5)
        let maxWidth = max(contentRight - contentLeft, 0.24)

        // Score boxes and anything else the caller pins to the sheet: a note
        // beside the answer must never run through the mark's own box.
        let boxObstacles = boxes.map {
            $0.rect.insetBy(dx: -0.004, dy: -0.004)
        } + obstacles.map { $0.insetBy(dx: -0.004, dy: -0.004) }
        let ocrObstacles = ocrBlocks.map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                .insetBy(dx: -0.003, dy: -0.003)
        }

        let ordered = boxes.sorted {
            $0.questionRef == $1.questionRef
                ? $0.rect.minY < $1.rect.minY
                : $0.questionRef < $1.questionRef
        }

        // With a real ink map the note is placed by what is actually on the
        // page, not by a rectangle around the printed lines: the note hunts
        // for white space near the answer and only settles on printed text
        // when the section has none. Without one (tests, exports that have no
        // bitmap) the rectangle rules below still hold.
        // Only the printed page may be covered by a note. An OCR line that
        // sits inside an answer region is the student's handwriting, and the
        // caller says so by leaving it out of this list.
        let printedRects = (printedBlocks ?? ocrBlocks).map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                .insetBy(dx: -0.003, dy: -0.003)
        }

        if let ink {
            return inkPlacements(
                ink: ink,
                ordered: ordered,
                texts: texts,
                aspect: aspect,
                content: (contentLeft, contentRight),
                pageBounds: pageBounds,
                anchors: answerAnchors,
                printed: printedRects,
                obstacles: boxObstacles
            )
        }

        var accepted: [CGRect] = []
        var result: [String: Placement] = [:]

        for box in ordered {
            if ProcessInfo.processInfo.arguments.contains("-noteDiagnostics") {
                NSLog("NOTE-SEEN %@ hasText=%d", box.questionRef, texts[box.questionRef] == nil ? 0 : 1)
            }
            guard let raw = texts[box.questionRef] else { continue }
            let text = shortened(raw)
            if ProcessInfo.processInfo.arguments.contains("-noteDiagnostics") {
                NSLog("NOTE-TEXT %@ raw=%d short=%d :: %@", box.questionRef, raw.count, text.count, text)
            }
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


    /// A note that only restates the verdict — "C correctly given." — says
    /// nothing the score box has not already said. On a multiple-choice grid
    /// that is fifteen notes over the paper for one mark lost, so those are
    /// dropped; a note earns its place only by carrying a reason.
    static func isRedundant(_ text: String) -> Bool {
        let filler: Set<String> = [
            "a", "b", "c", "d", "e", "correct", "correctly", "given",
            "right", "yes", "true", "ok", "okay", "option", "options",
            "answer", "chosen", "chose", "selected", "picked", "ticked",
        ]
        let words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { filler.contains($0) }
    }

    /// How far up or down the page a note may sit from the answer it is
    /// about. A note keeps to its own band: the same block of the page, not
    /// the block above or below.
    static let maximumVerticalDistance: CGFloat = 0.14

    /// Ink pixels a slot may hold that no OCR line accounts for — JPEG noise
    /// and the soft edge of a printed glyph, not a stroke of handwriting.
    private static let freeInkTolerance = 3

    // MARK: Ink-driven placement

    /// The prototype's rule, ported: every candidate slot is scored by
    /// `ink under it × 1000 + distance to the student's answer`, and the
    /// lowest wins. The multiplier is what makes white space a hard
    /// preference — one inked pixel costs more than any distance on the page —
    /// while still letting a note land on printed text when a section has no
    /// blank spot at all, which the paper allows and the teacher asked for.
    private static func inkPlacements(
        ink: PageInkMap,
        ordered: [ScoreBox],
        texts: [String: String],
        aspect: CGFloat,
        content: (left: CGFloat, right: CGFloat),
        pageBounds: CGRect,
        anchors: [String: CGPoint],
        printed: [CGRect],
        obstacles: [CGRect]
    ) -> [String: Placement] {
        var accepted: [CGRect] = []
        var result: [String: Placement] = [:]

        for box in ordered {
            guard let raw = texts[box.questionRef] else { continue }
            // The AI's anchor is the student's answer itself; a mark with no
            // anchor falls back to the box's outer edge, which is where the
            // answer ended as far as the boxes know.
            let anchor = anchors[box.questionRef]
                ?? CGPoint(x: box.rect.maxX, y: box.rect.midY)

            // One row of about ten words, or two very short sentences when the
            // pair still reads as a line. Two rows is the last resort, never
            // the aim: the prompt asks for ten words so this rarely decides.
            let text = shortened(twoSentences(of: raw))
            guard !text.isEmpty, !isRedundant(text) else { continue }

            let size = noteSize(text: text, aspect: aspect, content: content)
            if ProcessInfo.processInfo.arguments.contains("-noteDiagnostics") {
                NSLog("NOTE-DIAG \(box.questionRef) text=%d words=%d size=%.3fx%.3f",
                      text.count, text.split(separator: " ").count, size.width, size.height)
            }
            guard let frame = bestFrame(
                box: box.rect,
                anchor: anchor,
                size: size,
                content: content,
                pageBounds: pageBounds,
                ink: ink,
                printed: printed,
                accepted: accepted,
                obstacles: obstacles
            ) else {
                if ProcessInfo.processInfo.arguments.contains("-noteDiagnostics") {
                    NSLog("NOTE-DROPPED \(box.questionRef) no frame")
                }
                continue
            }

            if ProcessInfo.processInfo.arguments.contains("-noteDiagnostics") {
                NSLog("NOTE-PLACED \(box.questionRef) y=%.3f h=%.3f w=%.3f",
                      frame.minY, frame.height, frame.width)
            }
            accepted.append(frame.insetBy(dx: -0.003, dy: -0.003))
            result[box.questionRef] = Placement(frame: frame, text: text)
        }
        return result
    }

    /// The best slot for one note, or nil when every candidate would cover
    /// the student's writing.
    private static func bestFrame(
        box: CGRect,
        anchor: CGPoint,
        size: CGSize,
        content: (left: CGFloat, right: CGFloat),
        pageBounds: CGRect,
        ink: PageInkMap,
        printed: [CGRect],
        accepted: [CGRect],
        obstacles: [CGRect]
    ) -> CGRect? {
        var best: (frame: CGRect, score: CGFloat)?
        for candidate in candidates(
            box: box,
            anchor: anchor,
            size: size,
            content: content,
            pageBounds: pageBounds,
            ink: ink
        ) {
            // Notes never stack on each other, however blank the spot, and
            // never cross a score box.
            guard !accepted.contains(where: { $0.intersects(candidate) }) else { continue }
            guard !obstacles.contains(where: { $0.intersects(candidate) }) else { continue }

            // Never the student's writing. Printed text is allowed — a dense
            // paper leaves nowhere else — and the note draws itself more
            // solidly when it lands there, so the question and the comment do
            // not read through each other.
            let inked = ink.ink(in: candidate)
            let onPrinted = printed.reduce(0) { total, rect in
                let overlap = candidate.intersection(rect)
                guard !overlap.isNull, !overlap.isEmpty else { return total }
                return total + ink.ink(in: overlap)
            }
            let freeInk = inked - min(onPrinted, inked)
            guard freeInk <= Self.freeInkTolerance else { continue }

            // A note parked half a page from its answer is not a note about
            // that answer. It keeps to the answer's band; when the only blank
            // paper is in another block, the note is dropped and the sidebar
            // carries the reasoning instead.
            let centre = CGPoint(x: candidate.midX, y: candidate.midY)
            guard abs(centre.y - anchor.y) <= Self.maximumVerticalDistance else { continue }
            let dx = max(candidate.minX - anchor.x, anchor.x - candidate.maxX, 0)
            let dy = max(candidate.minY - anchor.y, anchor.y - candidate.maxY, 0)
            let distance = hypot(dx, dy) + 0.2 * hypot(centre.x - anchor.x, centre.y - anchor.y)
            // Blank paper first; print only when that is all there is.
            let score = (inked == 0 ? 0 : 10) + distance
            if best == nil || score < best!.score {
                best = (candidate, score)
            }
        }
        if let best { return best.frame }
        // Last resort: the strip immediately above the answer, then below it.
        // A comment the teacher can read — and that draws itself solid over
        // the question line — is worth more than a question that says nothing,
        // which is what a dense paper produced once notes stopped covering
        // print.
        // Full width: the strip sits above the answer, so the score box in the
        // margin is usually below it. The obstacle check below rejects the
        // frame only when it genuinely reaches one.
        let width = min(size.width, content.right - content.left)
        for y in [box.minY - size.height - 0.004, box.maxY + 0.004] {
            let frame = CGRect(x: content.left, y: y, width: width, height: size.height)
            guard frame.minY >= pageBounds.minY + 0.004,
                  frame.maxY <= pageBounds.maxY - 0.004
            else { continue }
            guard !obstacles.contains(where: { $0.intersects(frame) }) else { continue }
            guard !accepted.contains(where: { $0.intersects(frame) }) else { continue }
            // The last resort is the exception to "never over writing": on a
            // page with no blank paper at all, a comment over the answer's own
            // last line — drawn solid — beats a question that says nothing.
            return frame
        }
        return nil
    }

    /// Up to two short sentences when the pair still reads as one line.
    ///
    /// Models answer "one sentence" with a list often enough that the second
    /// sentence is usually the second half of the same thought — but past a
    /// short pair it is a paragraph, and the note keeps only the first.
    static func twoSentences(of text: String) -> String {
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let characters = Array(collapsed)
        var sentences: [String] = []
        var start = 0
        for index in characters.indices where ".!?".contains(characters[index]) {
            let endsHere = index == characters.count - 1
                || characters[index + 1] == " "
            guard endsHere else { continue }
            let sentence = String(characters[start...index])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            start = index + 1
        }
        if start < characters.count {
            let tail = String(characters[start...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { sentences.append(tail) }
        }
        guard let first = sentences.first else { return collapsed }
        guard sentences.count > 1 else { return first }
        let second = sentences[1]
        let words = first.split(separator: " ").count + second.split(separator: " ").count
        return words <= 12 ? first + " " + second : first
    }

    /// The part of the model's sentence that answers "why that number?".
    ///
    /// A lost mark is explained by what is missing, and models write those
    /// sentences as an account of the good work first — "benefit and cost
    /// limitation given, but no measure suggested". The clause after the "but"
    /// is the reason; the part before it is praise the teacher does not need,
    /// and worse, it is what a first-comma trim would keep.
    static func noteHeadline(_ sentence: String, lost: Bool) -> String {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        guard lost else {
            // Full marks: the first clause is the headline of what earned it.
            if let comma = text.firstIndex(of: ",") {
                let head = String(text[text.startIndex..<comma])
                if head.split(separator: " ").count >= 5 {
                    return head.trimmingCharacters(in: .whitespaces)
                }
            }
            return text
        }
        // Lost marks: lead with the gap.
        for marker in [" but ", " however, ", "; however ", " with no "] {
            if let range = text.range(of: marker, options: .caseInsensitive) {
                let start = marker == " with no "
                    ? text.index(range.lowerBound, offsetBy: " with ".count)
                    : range.upperBound
                let tail = text[start...].trimmingCharacters(in: .whitespaces)
                if tail.split(separator: " ").count >= 3 {
                    let headlined = tail.prefix(1).uppercased() + tail.dropFirst()
                    // A marker that leaves nothing behind keeps the sentence.
                    return headlined.trimmingCharacters(in: .whitespaces).isEmpty ? text : headlined
                }
            }
        }
        return text
    }

    /// Whether a question earns a note at all.
    ///
    /// What decides it is the *answer*, not the mark. A one-mark question can
    /// be a circled option — where the score box already says everything and a
    /// note only crowds the grid — or a written sentence that fully explains
    /// why the mark was lost. Gating on the mark alone hid every note on a
    /// paper whose whole second half is one-mark written answers, so the gate
    /// reads the answer's shape instead: a strip of paper (a ticked option, a
    /// word in a blank) gets no note, anything with a line of writing in it
    /// does.
    ///
    /// Without a detected region there is nothing to measure, and the old rule
    /// stands.
    static func wantsNote(maxMark: Double, region: NormalizedBox?) -> Bool {
        guard let region else { return maxMark > 1 }
        // A written answer spends width on the page. A ticked option or a word
        // in a blank is tall-ish but narrow, and a multi-line answer in a
        // narrow column is the one case the width test misses — both need to
        // be wider than a letter box before the height means anything.
        return region.w > 0.28 || (region.w > 0.10 && region.h > 0.05)
    }

    /// The note's height as a fraction of the page's width, shared by the
    /// placement and the overlay that draws it.
    static let noteFontFraction: CGFloat = 0.018

    /// How wide a note may be. Not the answer's column — the printed page is
    /// fair game for a note, and one row needs every point of it.
    private static func widestNoteWidth(content: (left: CGFloat, right: CGFloat)) -> CGFloat {
        min(max(content.right - content.left, 0.12), 0.92)
    }

    /// A note's page-normalized box, sized the way it is drawn: one row of
    /// about 1.5% of the page, as wide as its characters need. The caller
    /// keeps the text on one line, so the width is the only thing to size.
    ///
    /// This must stay equal to `MarkLabelOverlay.fontSize` as a page
    /// fraction: the placement measures the slot, the overlay draws into it,
    /// and a mismatch wraps the sentence or shrinks it.
    private static func noteSize(
        text: String,
        aspect: CGFloat,
        content: (left: CGFloat, right: CGFloat)
    ) -> CGSize {
        let font: CGFloat = noteFontFraction
        let padding: CGFloat = 0.008
        let perCharacter = font * 0.52
        // One tight line box. The old 1.35 left a full extra row of backing
        // under the words, which is why a one-line note looked like two.
        let lineHeight = font * 1.02 / max(aspect, 0.2)
        let estimated = CGFloat(text.count) * perCharacter + padding
        let width = min(max(estimated, 0.10), widestNoteWidth(content: content))
        // One row where the words fit; two when they do not, so the sentence
        // is never cut. Three would make it a paragraph — that belongs in the
        // sidebar.
        let perLine = max(Int(((width - padding) / perCharacter).rounded(.down)), 8)
        let lines = min(max(Int((Double(text.count) / Double(perLine)).rounded(.up)), 1), 2)
        return CGSize(width: width, height: lineHeight * CGFloat(lines) + 0.004)
    }

    /// The slots a note may try, in the order the prototype found them useful:
    /// on the answer's last line, above and below it, under the whole answer,
    /// a blank run at either column edge, then the printed question line.
    private static func candidates(
        box: CGRect,
        anchor: CGPoint,
        size: CGSize,
        content: (left: CGFloat, right: CGFloat),
        pageBounds: CGRect,
        ink: PageInkMap
    ) -> [CGRect] {
        let gap: CGFloat = 0.004
        var frames: [CGRect] = []

        // Beside the answer's end — first on its line, then vertically centred.
        frames.append(CGRect(x: anchor.x + gap, y: anchor.y - size.height, width: size.width, height: size.height))
        frames.append(CGRect(x: anchor.x + gap, y: anchor.y - size.height / 2, width: size.width, height: size.height))
        frames.append(CGRect(x: box.minX - gap - size.width, y: anchor.y - size.height / 2, width: size.width, height: size.height))
        // Above and below that point.
        frames.append(CGRect(x: anchor.x - size.width / 2, y: anchor.y - gap - size.height, width: size.width, height: size.height))
        frames.append(CGRect(x: anchor.x - size.width / 2, y: anchor.y + gap, width: size.width, height: size.height))
        // Under the whole answer, starting at the column's left edge.
        let under = max(box.maxY, anchor.y) + gap
        frames.append(CGRect(x: box.minX, y: under, width: size.width, height: size.height))
        frames.append(CGRect(x: box.maxX - size.width, y: under, width: size.width, height: size.height))
        frames.append(CGRect(x: content.left + gap, y: under, width: size.width, height: size.height))
        frames.append(CGRect(x: content.right - size.width - gap, y: under, width: size.width, height: size.height))
        // The printed question line, right then left: allowed, last.
        frames.append(CGRect(x: content.right - size.width - gap, y: box.minY - gap - size.height, width: size.width, height: size.height))
        frames.append(CGRect(x: content.left + gap, y: box.minY - gap - size.height, width: size.width, height: size.height))

        // A genuinely blank run down either column edge, nearest the answer.
        if let run = blankRun(
            ink: ink,
            x0: content.right - size.width - gap,
            x1: content.right - gap,
            height: size.height,
            from: anchor.y,
            bounds: pageBounds
        ) {
            frames.append(CGRect(x: content.right - size.width - gap, y: run, width: size.width, height: size.height))
        }
        if let run = blankRun(
            ink: ink,
            x0: content.left + gap,
            x1: content.left + gap + size.width,
            height: size.height,
            from: anchor.y,
            bounds: pageBounds
        ) {
            frames.append(CGRect(x: content.left + gap, y: run, width: size.width, height: size.height))
        }

        return frames.compactMap { clamped($0, in: pageBounds) }
    }

    /// Walks a narrow column outward from the answer, half a note at a time,
    /// and returns the first y where a whole note fits on blank paper.
    private static func blankRun(
        ink: PageInkMap,
        x0: CGFloat,
        x1: CGFloat,
        height: CGFloat,
        from y: CGFloat,
        bounds: CGRect
    ) -> CGFloat? {
        guard x1 > x0 else { return nil }
        let step = height / 2
        var down = y - height / 2
        var up = y - height / 2
        for _ in 0..<90 {
            if down >= bounds.minY, down + height <= bounds.maxY,
               ink.ink(in: CGRect(x: x0, y: down, width: x1 - x0, height: height)) == 0 {
                return down
            }
            if up >= bounds.minY, up + height <= bounds.maxY,
               ink.ink(in: CGRect(x: x0, y: up, width: x1 - x0, height: height)) == 0 {
                return up
            }
            down += step
            up -= step
        }
        return nil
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

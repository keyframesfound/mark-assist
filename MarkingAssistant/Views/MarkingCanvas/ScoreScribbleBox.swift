import PencilKit
import SwiftUI
import UIKit

/// The system's handwriting recogniser, in the score box.
///
/// Apple's recogniser is the one behind the Chinese handwriting keyboard and
/// Scribble: you write a glyph and it becomes text, instantly, without a
/// keyboard. It is not a public drawing API, but a text field is a public door
/// into it — so each score box carries a transparent, keyboard-less field with
/// Scribble attached. Writing "2" in the box produces "2" as text; a number
/// written anywhere else on the page stays ink and goes to the stroke reader.
struct ScoreScribbleBox: View {
    let box: ScoreBox
    let maxMark: Double
    /// True while a pen is in hand — the box is only a target then.
    var isActive: Bool = true
    /// Points to slide the box up when the page is shown through a crop.
    var pageOffsetY: CGFloat = 0
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onScore: (Double) -> Void
    /// A tap (not a stroke) asks the workspace to show this mark's reasoning.
    var onTap: () -> Void = {}
    /// The pencil path, in page-normalized coordinates, as the teacher drew it.
    /// Scribble consumes the strokes it reads, so the ink is captured beside it
    /// and committed to the page — the score is typed *and* the working stays
    /// on the paper.
    var onStroke: ([[CGPoint]]) -> Void = { _ in }

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    /// Scribble is only worth mounting when the person actually writes with a
    /// Pencil — otherwise the field would sit over the box and swallow the
    /// handwriting that the ink reader still handles. `-forceScribble` is the
    /// escape hatch for checking it on a device whose settings disagree.
    static var isScribbleAvailable: Bool {
        UIScribbleInteraction.isPencilInputExpected
            || ProcessInfo.processInfo.arguments.contains("-forceScribble")
    }

    private var scribbleAvailable: Bool { Self.isScribbleAvailable }

    var body: some View {
        if isActive, scribbleAvailable {
            ScoreScribbleField(
                maxMark: maxMark,
                onScore: onScore,
                onTap: onTap,
                onStroke: { lines in onStroke(normalized(lines)) }
            )
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY + pageOffsetY)
                // The mark itself is the accessible value; the field is an
                // input surface, not something to read out.
                .accessibilityHidden(true)
        }
    }

    /// The field's own coordinates → page fractions, the space every mark,
    /// stroke and exported page already speaks.
    private func normalized(_ lines: [[CGPoint]]) -> [[CGPoint]] {
        let origin = CGPoint(x: frame.minX, y: frame.minY + pageOffsetY)
        return lines.map { line in
            line.map { point in
                CGPoint(
                    x: (origin.x + point.x) / max(pageWidth, 1),
                    y: (origin.y + point.y) / max(pageHeight, 1)
                )
            }
        }
    }
}

private struct ScoreScribbleField: UIViewRepresentable {
    let maxMark: Double
    let onScore: (Double) -> Void
    let onTap: () -> Void
    let onStroke: ([[CGPoint]]) -> Void

    func makeUIView(context: Context) -> ScribbleTextField {
        let field = ScribbleTextField()
        field.maxMark = maxMark
        field.onScore = onScore
        field.onTap = onTap
        field.onStroke = onStroke
        return field
    }

    func updateUIView(_ field: ScribbleTextField, context: Context) {
        field.maxMark = maxMark
        field.onScore = onScore
        field.onTap = onTap
        field.onStroke = onStroke
    }
}

/// A text field that exists only to host Scribble: no text, no caret, no
/// keyboard, no visible chrome.
final class ScribbleTextField: UITextField, UIScribbleInteractionDelegate, UIGestureRecognizerDelegate {
    var maxMark: Double = 0
    var onScore: (Double) -> Void = { _ in }
    /// A tap on the box, distinct from a handwriting stroke.
    var onTap: () -> Void = {}
    /// The recognised number, drawn back into the box as ink after Scribble
    /// commits its text. Scribble replaces the glyph it drew with the text;
    /// this is how the number stays on the paper.
    var onStroke: (([[CGPoint]]) -> Void) = { _ in }


    /// Set while the field's own text is being cleared, so the clearing does
    /// not look like another score.
    private var isResetting = false
    private var settleWorkItem: DispatchWorkItem?
    /// One box writes at a time. Scribble streams into whichever field is
    /// first responder, so a teacher moving straight from one box to the next
    /// has to hand focus over explicitly — otherwise the second box's strokes
    /// are read by the first field, rejected as outside its bounds, and lost.
    private static weak var activeField: ScribbleTextField?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        borderStyle = .none
        // A number pad keeps the recogniser in numeric territory, and an empty
        // input view means a stray tap can never summon a keyboard over the
        // paper.
        keyboardType = .decimalPad
        inputView = UIView(frame: .zero)
        autocorrectionType = .no
        spellCheckingType = .no
        smartInsertDeleteType = .no
        smartQuotesType = .no
        smartDashesType = .no
        textContentType = .none
        addInteraction(UIScribbleInteraction(delegate: self))
        addTarget(self, action: #selector(textChanged), for: .editingChanged)
        // Tapping opens the reasoning sidebar. The recogniser must not cancel
        // the field's own handling or Scribble's handwriting session.
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("not supported")
    }

    // MARK: Scribble

    func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool {
        bounds.contains(location)
    }

    /// The real Scribble delegate callback. (`willBeginAt:` is not part of
    /// `UIScribbleInteractionDelegate`; implementing that selector did
    /// nothing, so the first box kept the writing session and the next box's
    /// number was lost.)
    ///
    /// Scribble focuses the target text input itself as soon as writing
    /// begins, so this deliberately does not resign or focus anything: doing
    /// that cancelled the previous box's transcription before its text had
    /// arrived. It only commits any text the previous box already received.
    func scribbleInteractionWillBeginWriting(_ interaction: UIScribbleInteraction) {
        // The box the teacher just left finishes on its own clock. Flushing it
        // here — a whole-page ink re-encode plus a model write, then resigning
        // the field — spent the first frames of THIS stroke and killed the
        // session, so the next number was dropped. Only claim the session.
        //
        // Scribble normally focuses the target input itself, but with one
        // transparent field per box the previous field can keep the session.
        // Focusing here is what makes the next box's number its own.
        if let active = Self.activeField, active !== self {
            // Cheap flush: parse and clear the box the teacher just left, so
            // its number is captured even if Scribble has not finished
            // transcribing it. The expensive half (glyph extraction, the page's
            // ink re-encode and the model write) is deferred below, and the
            // field is NOT resigned — doing that mid-session is what dropped
            // the next box's strokes.
            active.settle()
        }
        Self.activeField = self
        if !isFirstResponder { becomeFirstResponder() }
    }

    func scribbleInteractionDidFinishWriting(_ interaction: UIScribbleInteraction) {
        settleWorkItem?.cancel()
        settle()
        if Self.activeField === self { Self.activeField = nil }
    }

    @objc private func handleTap() {
        onTap()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: Reading

    @objc private func textChanged() {
        guard !isResetting else { return }
        // Scribble streams characters as it recognises them; wait for the
        // stroke to finish rather than settling on "2" of "2.5".
        settleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settle() }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func settle() {
        guard !isResetting else { return }
        let text = self.text ?? ""
        guard let candidate = WrittenMarkRecognizer.parse(text),
              candidate.mark <= maxMark + 0.001
        else {
            // Not a number we can trust — leave the box clean for a retry.
            if !text.isEmpty { reset() }
            return
        }
        MarkingLog.debug("SCRIBBLE-SCORE text=\(text) value=\(candidate.mark)")
        // Clear the field now so the next stroke starts clean, then do the
        // expensive half — glyph extraction, re-encoding the page's ink, the
        // mark write — after the event that asked for it. Running those inside
        // the touch is what ate the next box's first strokes.
        let linesRect = bounds
        // Everything the callbacks reach for — the mark write, its save, the
        // Drive schedule, glyph extraction — belongs after the touch that
        // asked for it. Writing four boxes in a row must not run four model
        // saves inside four strokes.
        reset()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onScore(candidate.mark)
            // Scribble consumed the hand-drawn glyph; redraw the recognised
            // number as ink in the same box so the teacher's mark stays on the
            // paper.
            let lines = NumberLettering.lines(for: text, in: linesRect)
            if !lines.isEmpty { self.onStroke(lines) }
        }
    }

    private func reset() {
        isResetting = true
        text = ""
        isResetting = false
    }
}


/// Redraws a recognised number as handwriting-shaped ink.
///
/// Scribble owns the reading — that is the accurate, native path — but it
/// replaces the glyph it drew with text, which left the score box looking
/// empty. These are the same digits as strokes, so the number stays on the
/// page, exports with it, and is erased like any other ink.
enum NumberLettering {
    /// Handwriting faces that ship with iOS, best first. A printed fallback
    /// still beats an empty box.
    private static let faces = [
        "Noteworthy-Bold",
        "BradleyHandITCTT-Bold",
        "SnellRoundhand-Black",
        "MarkerFelt-Wide",
    ]

    /// Polylines in `rect`'s coordinates, one per glyph contour.
    static func lines(for text: String, in rect: CGRect) -> [[CGPoint]] {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, rect.width > 8, rect.height > 8 else { return [] }
        let font = fittedFont(for: clean, in: rect)
        let glyphs = glyphs(for: clean, font: font)
        guard !glyphs.isEmpty else { return [] }

        let advances = advances(for: glyphs, font: font)
        let width = advances.reduce(0, +) + CGFloat(max(glyphs.count - 1, 0)) * 1.5
        let capHeight = CTFontGetCapHeight(font)
        var penX = rect.midX - width / 2
        // Sit the digits on the box's optical centre: cap height / 2 above the
        // baseline is the middle of what a reader sees.
        let baseline = rect.midY + capHeight / 2

        var lines: [[CGPoint]] = []
        for (index, glyph) in glyphs.enumerated() {
            defer { penX += advances[index] + 1.5 }
            guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
            var flip = CGAffineTransform(
                a: 1, b: 0, c: 0, d: -1,
                tx: penX, ty: baseline
            )
            guard let upright = path.copy(using: &flip) else { continue }
            lines.append(contentsOf: polylines(of: upright, in: rect))
        }
        return lines
    }

    private static func font(size: CGFloat) -> CTFont {
        for name in faces {
            if let font = UIFont(name: name, size: size) {
                return font as CTFont
            }
        }
        return UIFont.systemFont(ofSize: size, weight: .semibold) as CTFont
    }

    private static func fittedFont(for text: String, in rect: CGRect) -> CTFont {
        var size = rect.height * 0.74
        for _ in 0..<8 {
            let font = font(size: size)
            let glyphs = glyphs(for: text, font: font)
            let advances = advances(for: glyphs, font: font)
            let width = advances.reduce(0, +) + CGFloat(max(glyphs.count - 1, 0)) * 1.5
            guard width > rect.width * 0.86 else { break }
            size *= max(rect.width * 0.86 / width, 0.5)
        }
        return font(size: size)
    }

    private static func glyphs(for text: String, font: CTFont) -> [CGGlyph] {
        let characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else {
            return []
        }
        return glyphs.filter { $0 != 0 }
    }

    private static func advances(for glyphs: [CGGlyph], font: CTFont) -> [CGFloat] {
        var values = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &values, glyphs.count)
        return values.map { CGFloat($0.width) }
    }

    /// Flattens a glyph outline into strokable polylines. Each contour is its
    /// own line so separate counters ("4", "0") close cleanly.
    private static func polylines(of path: CGPath, in rect: CGRect) -> [[CGPoint]] {
        var lines: [[CGPoint]] = []
        var current: [CGPoint] = []
        var contourStart: CGPoint?

        func append(_ point: CGPoint) {
            guard rect.insetBy(dx: -2, dy: -2).contains(point) else { return }
            if let last = current.last, hypot(last.x - point.x, last.y - point.y) < 0.35 {
                return
            }
            current.append(point)
        }

        func finish() {
            if current.count > 1 { lines.append(current) }
            current = []
        }

        path.applyWithBlock { elementPointer in
            let element = elementPointer.pointee
            switch element.type {
            case .moveToPoint:
                finish()
                contourStart = element.points[0]
                append(element.points[0])
            case .addLineToPoint:
                append(element.points[0])
            case .addQuadCurveToPoint:
                guard let start = current.last else { return }
                let control = element.points[0]
                let end = element.points[1]
                for step in 1...10 {
                    let t = CGFloat(step) / 10
                    let inverse = 1 - t
                    append(CGPoint(
                        x: inverse * inverse * start.x + 2 * inverse * t * control.x + t * t * end.x,
                        y: inverse * inverse * start.y + 2 * inverse * t * control.y + t * t * end.y
                    ))
                }
            case .addCurveToPoint:
                guard let start = current.last else { return }
                let control1 = element.points[0]
                let control2 = element.points[1]
                let end = element.points[2]
                for step in 1...14 {
                    let t = CGFloat(step) / 14
                    let inverse = 1 - t
                    let a = inverse * inverse * inverse
                    let b = 3 * inverse * inverse * t
                    let c = 3 * inverse * t * t
                    let d = t * t * t
                    append(CGPoint(
                        x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                        y: a * start.y + b * control1.y + c * control2.y + d * end.y
                    ))
                }
            case .closeSubpath:
                if let start = contourStart { append(start) }
                finish()
            @unknown default:
                finish()
            }
        }
        finish()
        return lines
    }
}

/// Turns a captured pencil path into real page ink: persisted with the page,
/// exported in the PDF, and identical on every crop that shows it.
enum ScoreInk {
    /// Adds the handwriting to the page. When the box already holds a number
    /// it is replaced: a score box keeps one score, not a pile of attempts.
    static func append(
        _ lines: [[CGPoint]],
        to page: SubmissionPage,
        ink: PKInk,
        replacing box: CGRect? = nil
    ) -> Data? {
        let data = append(
            lines,
            to: page.pkDrawingData,
            pageWidth: page.width,
            pageHeight: page.height,
            ink: ink,
            replacing: box
        )
        page.pkDrawingData = data
        return data
    }

    /// The same append, expressed for a snapshot: no model touched, safe on any
    /// thread. `PageCompositeView` hands the page's values in and does the
    /// assignment back on the main actor.
    static func append(
        _ lines: [[CGPoint]],
        to data: Data?,
        pageWidth: Double,
        pageHeight: Double,
        ink: PKInk,
        replacing box: CGRect? = nil
    ) -> Data? {
        guard !lines.isEmpty else { return nil }
        let drawing = data.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        let existing = box.map { rect in
            let pageRect = CGRect(
                x: rect.minX * pageWidth,
                y: rect.minY * pageHeight,
                width: rect.width * pageWidth,
                height: rect.height * pageHeight
            ).insetBy(dx: -12, dy: -12)
            return PKDrawing(strokes: drawing.strokes.filter { stroke in
                !stroke.renderBounds.intersects(pageRect)
            })
        } ?? drawing
        let strokes: [PKStroke] = lines.compactMap { line in
            guard line.count > 1 else { return nil }
            let points = line.enumerated().map { index, fraction in
                PKStrokePoint(
                    location: CGPoint(
                        x: fraction.x * pageWidth,
                        y: fraction.y * pageHeight
                    ),
                    timeOffset: TimeInterval(index) * 0.008,
                    size: CGSize(width: 5, height: 5),
                    opacity: 1,
                    force: 1,
                    azimuth: 0,
                    altitude: .pi / 2
                )
            }
            return PKStroke(
                ink: ink,
                path: PKStrokePath(controlPoints: points, creationDate: Date())
            )
        }
        guard !strokes.isEmpty else { return nil }
        return PKDrawing(strokes: existing.strokes + strokes).dataRepresentation()
    }
}

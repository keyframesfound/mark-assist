import Observation
import PencilKit
import SwiftUI
import UIKit
import os

private let scribbleLog = Logger(subsystem: "hk.edu.ssc.markassist", category: "scribble")

/// Watches the one flag that decides whether a score box can host Scribble.
///
/// `isPencilInputExpected` is false until iOS finishes setting Scribble up, and
/// on a cold launch it can still be false while the first paper is already on
/// screen. A view that read it once and stored the answer stayed dead for the
/// rest of the session, which is exactly what made the boxes unwritable on
/// first open.
@Observable
final class ScribbleSupport {
    static let shared = ScribbleSupport()

    /// Bumped whenever the availability answer changes. Views read it so
    /// SwiftUI re-evaluates them; the flag itself is read live, below.
    private(set) var revision = 0

    static var isAvailable: Bool {
        UIScribbleInteraction.isPencilInputExpected
            || ProcessInfo.processInfo.arguments.contains("-forceScribble")
    }

    private var lastSeen = ScribbleSupport.isAvailable
    private var poller: Task<Void, Never>?

    /// Starts the poll that notices the flag flipping. The value itself is
    /// never cached: the system flag can stay false longer than any poll window
    /// we pick, so a stored `false` would never recover. Only the *change* is
    /// recorded — every view still asks `isAvailable` on each render.
    func start() {
        guard poller == nil else { return }
        poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let available = Self.isAvailable
                guard available != self.lastSeen else { continue }
                self.lastSeen = available
                self.revision &+= 1
            }
        }
    }
}

/// One page's worth of score-box fields. Scribble binds a session to a field,
/// so moving between boxes has to hand that session over; keeping the handle
/// per page means a write on one student's paper can never settle another's.
final class ScribbleSession {
    weak var active: ScribbleTextField?
}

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
    /// The page's field graph. Required, not defaulted: a box that quietly got
    /// a private session would lose the handover and drop the next box's
    /// strokes, which is the bug this exists to prevent.
    var session: ScribbleSession
    let maxMark: Double
    /// True while a pen is in hand — the box is only a target then.
    var isActive: Bool = true
    /// Points to slide the box up when the page is shown through a crop.
    var pageOffsetY: CGFloat = 0
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onScore: (Double) -> Void
    /// The pencil path, in page-normalized coordinates, as the teacher drew it.
    /// Scribble consumes the strokes it reads, so the ink is captured beside it
    /// and committed to the page — the score is typed *and* the working stays
    /// on the paper.
    var onStroke: ([[CGPoint]]) -> Void = { _ in }

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    /// Whether the field should stay in the accessibility tree. Off in the
    /// app (the box already reads out its mark), on under the test harness.
    static var exposedToTests: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTesting")
    }

    /// Scribble is only worth mounting when the person actually writes with a
    /// Pencil — otherwise the field would sit over the box and swallow the
    /// handwriting that the ink reader still handles. `-forceScribble` is the
    /// escape hatch for checking it on a device whose settings disagree.
    static var isScribbleAvailable: Bool {
        ScribbleSupport.isAvailable
    }

    /// Reads the live flag, and touches `revision` only so SwiftUI knows to
    /// ask again when the system flips the answer after launch.
    private var scribbleAvailable: Bool {
        _ = ScribbleSupport.shared.revision
        return Self.isScribbleAvailable
    }

    /// A Pencil landing a few points off the drawn square still writes, but
    /// the slop only grows toward the page edge. Widening into the answer
    /// would steal the ticks teachers draw there, and those go to the ink
    /// reader.
    private var hitSlop: UIEdgeInsets {
        let vertical = min(3, max(0, ScoreBox.gap * pageHeight / 2 - 1))
        let outward: CGFloat = 10
        let hugsRight = box.rect.midX > 0.5
        return UIEdgeInsets(top: vertical, left: hugsRight ? 0 : outward,
                            bottom: vertical, right: hugsRight ? outward : 0)
    }

    var body: some View {
        if isActive, scribbleAvailable {
            ScoreScribbleField(
                maxMark: maxMark,
                session: session,
                boxRef: box.questionRef,
                hitSlop: hitSlop,
                onScore: onScore,
                onStroke: { lines in onStroke(normalized(lines)) }
            )
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY + pageOffsetY)
                // The mark itself is the accessible value; the field is an
                // input surface, not something to read out. The test harness
                // is the exception: there is no way to write with a Pencil
                // from XCUITest, so typing into the field is the only way to
                // exercise the settlement path end to end.
                .accessibilityHidden(!Self.exposedToTests)
                .accessibilityIdentifier("scribble-\(box.questionRef)")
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
    let session: ScribbleSession
    let boxRef: String
    let hitSlop: UIEdgeInsets
    let onScore: (Double) -> Void
    let onStroke: ([[CGPoint]]) -> Void

    func makeUIView(context: Context) -> ScribbleTextField {
        let field = ScribbleTextField()
        field.maxMark = maxMark
        field.boxRef = boxRef
        field.hitSlop = hitSlop
        field.session = session
        field.onScore = onScore
        field.onStroke = onStroke
        return field
    }

    func updateUIView(_ field: ScribbleTextField, context: Context) {
        field.maxMark = maxMark
        field.boxRef = boxRef
        field.hitSlop = hitSlop
        field.session = session
        field.onScore = onScore
        field.onStroke = onStroke
    }
}

/// A text field that exists only to host Scribble: no text, no caret, no
/// keyboard, no visible chrome.
final class ScribbleTextField: UITextField, UIScribbleInteractionDelegate {
    var maxMark: Double = 0
    var onScore: (Double) -> Void = { _ in }
    /// The recognised number, drawn back into the box as ink after Scribble
    /// commits its text. Scribble replaces the glyph it drew with the text;
    /// this is how the number stays on the paper.
    var onStroke: (([[CGPoint]]) -> Void) = { _ in }
    /// Which score box this field writes into — carried for the log, so a
    /// rejected write names the box instead of an anonymous field.
    var boxRef = ""
    /// Grown toward the page edge so a Pencil landing just outside the square
    /// still writes; zero on the answer side, which belongs to the ink reader.
    var hitSlop = UIEdgeInsets.zero
    /// The page's session graph. Nil-safe: a field without a page handle still
    /// reads and writes, it just cannot hand the session to a sibling box.
    weak var session: ScribbleSession?


    /// Set while the field's own text is being cleared, so the clearing does
    /// not look like another score.
    private var isResetting = false
    private var settleWorkItem: DispatchWorkItem?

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
    }

    required init?(coder: NSCoder) {
        fatalError("not supported")
    }

    /// The drawn square plus its slop. Kept as one computation so hit testing,
    /// Scribble's own begin test and the gesture recognisers all agree on what
    /// "inside this box" means.
    private var hitBounds: CGRect {
        CGRect(x: bounds.minX - hitSlop.left,
               y: bounds.minY - hitSlop.top,
               width: bounds.width + hitSlop.left + hitSlop.right,
               height: bounds.height + hitSlop.top + hitSlop.bottom)
    }

    /// The Pencil is the only thing allowed to land on this field.
    ///
    /// It is a UITextField, so a finger tap focuses it and iOS puts the
    /// text-editing menu ("Select All", "Insert Space") over the paper — the
    /// box then looks broken exactly where a written score turns it green.
    /// The field exists only to host Scribble, which writes with a Pencil; a
    /// finger belongs to the canvas underneath, whose own tap opens the
    /// question's reasoning. So direct touches are handed straight down.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard hitBounds.contains(point) else { return false }
        if let touches = event?.allTouches, touches.contains(where: { $0.type == .direct }) {
            return false
        }
        return true
    }

    /// Nothing this field can do belongs in an edit menu: it has no text to
    /// select, cut, copy or paste, and a menu over the paper is the bug this
    /// class exists to avoid. Scribble's insertion does not route through
    /// here, so disabling every action costs the recogniser nothing.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        false
    }

    /// No caret, no selection handles — the field draws nothing of its own.
    override func caretRect(for position: UITextPosition) -> CGRect {
        .null
    }

    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        []
    }

    // MARK: Scribble

    func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool {
        hitBounds.contains(location)
    }

    /// The real Scribble delegate callback. (`willBeginAt:` is not part of
    /// `UIScribbleInteractionDelegate`; implementing that selector did
    /// nothing, so the first box kept the writing session and the next box's
    /// number was lost.)
    ///
    /// Scribble focuses the target text input itself as soon as writing
    /// begins, but with one transparent field per box the previous field can
    /// keep the session. Settling it here captures whatever it already
    /// transcribed; resigning it is what actually releases the stream.
    func scribbleInteractionWillBeginWriting(_ interaction: UIScribbleInteraction) {
        if let active = session?.active, active !== self {
            // Cheap flush: parse and clear the box the teacher just left, so
            // its number is captured even if Scribble has not finished
            // transcribing it. The expensive half (glyph extraction, the page's
            // ink re-encode and the model write) is already deferred to the
            // main queue inside `settle()`, so this costs the new stroke no
            // time.
            active.settle()
            // The resignation is the handover: Scribble streams into the field it
            // is bound to, so without this the next box's strokes land in the one
            // just left and are read as outside its bounds.
            active.resignFirstResponder()
        }
        session?.active = self
        if !isFirstResponder { becomeFirstResponder() }
        scribbleLog.notice("begin box=\(self.boxRef, privacy: .public) firstResponder=\(self.isFirstResponder, privacy: .public)")
    }

    func scribbleInteractionDidFinishWriting(_ interaction: UIScribbleInteraction) {
        settleWorkItem?.cancel()
        settle()
        if session?.active === self { session?.active = nil }
        scribbleLog.notice("finish box=\(self.boxRef, privacy: .public)")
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
        // Split from one compound guard so every rejection names its reason:
        // "no score arrived" and "the score was out of range" look identical
        // in the field, and the difference is the whole bug report.
        guard let candidate = WrittenMarkRecognizer.parse(text) else {
            scribbleLog.notice("reject box=\(self.boxRef, privacy: .public) reason=parse text=\(text, privacy: .public)")
            if !text.isEmpty { reset() }
            return
        }
        guard maxMark > 0 else {
            scribbleLog.notice("reject box=\(self.boxRef, privacy: .public) reason=maxMarkZero value=\(candidate.mark)")
            reset()
            return
        }
        guard candidate.mark <= maxMark + 0.001 else {
            scribbleLog.notice("reject box=\(self.boxRef, privacy: .public) reason=overMax value=\(candidate.mark) max=\(self.maxMark)")
            reset()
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

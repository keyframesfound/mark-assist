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
    private var scribbleAvailable: Bool {
        UIScribbleInteraction.isPencilInputExpected
            || ProcessInfo.processInfo.arguments.contains("-forceScribble")
    }

    var body: some View {
        if isActive, scribbleAvailable {
            ScoreScribbleField(
                maxMark: maxMark,
                onScore: onScore,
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
    let onStroke: ([[CGPoint]]) -> Void

    func makeUIView(context: Context) -> ScribbleScoreHost {
        let host = ScribbleScoreHost()
        host.onStroke = onStroke
        host.field.maxMark = maxMark
        host.field.onScore = onScore
        return host
    }

    func updateUIView(_ host: ScribbleScoreHost, context: Context) {
        host.onStroke = onStroke
        host.field.maxMark = maxMark
        host.field.onScore = onScore
    }
}

/// The field, plus a pencil watcher on the *container*.
///
/// A recognizer attached to the field itself never saw the touches: Scribble
/// takes them first, so the handwriting was drawn by the system, then vanished
/// when the recogniser committed text. One level up the hierarchy sees them
/// too, and keeps the path.
final class ScribbleScoreHost: UIView {
    let field = ScribbleTextField()
    var onStroke: (([[CGPoint]]) -> Void)?
    private let observer = PencilStrokeObserver()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: topAnchor),
            field.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        observer.onStroke = { [weak self] lines in self?.onStroke?(lines) }
        addGestureRecognizer(observer)
    }

    required init?(coder: NSCoder) {
        fatalError("not supported")
    }
}

/// A text field that exists only to host Scribble: no text, no caret, no
/// keyboard, no visible chrome.
final class ScribbleTextField: UITextField, UIScribbleInteractionDelegate {
    var maxMark: Double = 0
    var onScore: (Double) -> Void = { _ in }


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

    // MARK: Scribble

    func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool {
        bounds.contains(location)
    }

    func scribbleInteraction(_ interaction: UIScribbleInteraction, willBeginAt location: CGPoint) {
        // Scribble writes into the focused field; with no keyboard attached,
        // focusing is silent.
        becomeFirstResponder()
    }

    func scribbleInteractionDidFinishWriting(_ interaction: UIScribbleInteraction) {
        settleWorkItem?.cancel()
        settle()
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
        NSLog("SCRIBBLE-SCORE text=%@ value=%.1f", text, candidate.mark)
        reset()
        onScore(candidate.mark)
    }

    private func reset() {
        isResetting = true
        text = ""
        isResetting = false
    }
}


/// Records a Pencil path without taking it from anything else.
///
/// It never leaves `.possible`, so it cannot win a gesture conflict, and with
/// `cancelsTouchesInView` off the field still receives every touch. Scribble
/// does the reading; this only keeps the ink.
final class PencilStrokeObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onStroke: (([[CGPoint]]) -> Void)?

    private var lines: [[CGPoint]] = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .pencil, let view else { return }
        lines = [[touch.location(in: view)]]
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .pencil,
              let view, var line = lines.last
        else { return }
        let samples = event.coalescedTouches(for: touch) ?? [touch]
        line.append(contentsOf: samples.map { $0.location(in: view) })
        lines[lines.count - 1] = line
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, touch.type == .pencil, let view, var line = lines.last {
            line.append(touch.location(in: view))
            lines[lines.count - 1] = line
        }
        let finished = lines.filter { $0.count > 1 }
        lines = []
        // Stay out of the way: this recognizer only ever reports.
        state = .failed
        if !finished.isEmpty { onStroke?(finished) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lines = []
        state = .failed
    }

    override func reset() {
        lines = []
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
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
        guard !lines.isEmpty else { return nil }
        let drawing = page.pkDrawingData.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        let existing = box.map { rect in
            let pageRect = CGRect(
                x: rect.minX * page.width,
                y: rect.minY * page.height,
                width: rect.width * page.width,
                height: rect.height * page.height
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
                        x: fraction.x * page.width,
                        y: fraction.y * page.height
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
        let data = PKDrawing(strokes: existing.strokes + strokes).dataRepresentation()
        page.pkDrawingData = data
        return data
    }
}

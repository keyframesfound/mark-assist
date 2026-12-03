import PencilKit
import SwiftUI

/// Ink diagnostics for the marking canvas, off unless the app is launched with
/// `-inkLog` and absent from release builds entirely. These lines sit on the
/// stroke path — one per settled mark, per repair, per recognised number — so
/// an unconditional `NSLog` meant formatting strings on the main thread while
/// the pen was down.
enum MarkingLog {
    #if DEBUG
    private static let isEnabled = ProcessInfo.processInfo.arguments.contains("-inkLog")
    #endif

    /// The message is only built when the flag is on.
    static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard isEnabled else { return }
        NSLog("%@", message())
        #endif
    }
}

/// One ink's colour and nib. Each pen and the highlighter carry their own, and
/// tapping a tool that is already in hand opens them.
struct InkStyle: Equatable {
    var color: UIColor
    var width: CGFloat
    /// Highlighter ink stays transparent over the printed answer.
    var isHighlighter = false

    var pkInk: PKInk {
        PKInk(isHighlighter ? .marker : .pen, color: color)
    }

    /// The three nibs offer on the popover, in page-image points.
    var widths: [CGFloat] {
        isHighlighter ? [16, 26, 36] : [3, 4.5, 7.5]
    }
}

/// Marking instruments offered in the floating tool strip.
enum MarkingTool: String, CaseIterable, Identifiable {
    case redPen, bluePen, highlighter, eraser

    var id: String { rawValue }

    /// The six inks a teacher actually reaches for, deep enough to read on a
    /// white worksheet.
    static let penPalette: [UIColor] = [
        UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1), // the guidelines' deep red
        UIColor(red: 0.16, green: 0.35, blue: 0.70, alpha: 1),
        UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1),
        UIColor(red: 0.12, green: 0.42, blue: 0.23, alpha: 1),
        UIColor(red: 0.42, green: 0.18, blue: 0.62, alpha: 1),
        UIColor(red: 0.77, green: 0.34, blue: 0.10, alpha: 1),
    ]

    static let highlighterPalette: [UIColor] = [
        UIColor(red: 1.00, green: 0.90, blue: 0.25, alpha: 0.55),
        UIColor(red: 0.55, green: 0.93, blue: 0.55, alpha: 0.50),
        UIColor(red: 1.00, green: 0.62, blue: 0.78, alpha: 0.50),
        UIColor(red: 0.55, green: 0.82, blue: 1.00, alpha: 0.50),
        UIColor(red: 1.00, green: 0.72, blue: 0.42, alpha: 0.50),
        UIColor(red: 0.80, green: 0.66, blue: 1.00, alpha: 0.50),
    ]

    var palette: [UIColor] {
        self == .highlighter ? Self.highlighterPalette : Self.penPalette
    }

    var defaultStyle: InkStyle {
        switch self {
        case .redPen:
            // The canvas draws in page-image coordinates and is scaled down to
            // the screen, so the width is sized to land at ~3pt on glass.
            InkStyle(color: Self.penPalette[0], width: 4.5)
        case .bluePen:
            InkStyle(color: Self.penPalette[1], width: 4.5)
        case .highlighter:
            InkStyle(color: Self.highlighterPalette[0], width: 26, isHighlighter: true)
        case .eraser:
            InkStyle(color: .clear, width: 0)
        }
    }

    var pkTool: PKTool { instrument(defaultStyle) }

    func instrument(_ style: InkStyle) -> PKTool {
        switch self {
        case .eraser:
            return PKEraserTool(.vector)
        case .redPen, .bluePen, .highlighter:
            return PKInkingTool(
                style.isHighlighter ? .marker : .pen,
                color: style.color,
                width: style.width
            )
        }
    }

    var symbol: String {
        switch self {
        case .redPen: "pencil.tip.crop.circle"
        case .bluePen: "pencil.tip.crop.circle.badge.plus"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        }
    }

    var swatch: Color {
        switch self {
        case .redPen: MAInk.pen
        case .bluePen: .blue
        case .highlighter: .yellow
        case .eraser: MAColor.onSurfaceVariant
        }
    }

    var title: String {
        switch self {
        case .redPen: "Red Pen"
        case .bluePen: "Blue Pen"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        }
    }
}

/// Shared tool + canvas handle so the floating strip can drive the PencilKit canvas.
/// The workspace opens in scroll mode — navigation first, ink on demand —
/// which is how GoodNotes reads: fingers move pages, the pen marks them.
/// On real hardware the canvas is pencil-only anyway, so scrolling never
/// needs the toggle; it exists for environments where the mouse/finger draws.
@MainActor
final class CanvasToolController: ObservableObject {
    @Published var selectedTool: MarkingTool = .redPen
    /// Colour + nib per tool, remembered across launches.
    @Published private(set) var inkStyles: [MarkingTool: InkStyle] = [:]
    @Published var isPanMode = true
    /// Bookmark tool: the paper's overlays take over touches so the teacher
    /// can drag out review rectangles; ink input is suspended.
    @Published var isBookmarkToolActive = false
    /// Every page's canvas, weakly held so student switches clean up.
    /// Interaction and tool state must apply to ALL of them — enabling only
    /// the last-registered canvas left earlier pages un-inkable.
    private let canvases = NSHashTable<AnyObject>.weakObjects()
    /// A replacement canvas can mount while the previous one is still encoding.
    fileprivate struct PendingDrawing {
        let drawing: PKDrawing
        let source: UUID
        let revision: Int
    }
    fileprivate var pendingDrawings: [UUID: PendingDrawing] = [:]
    /// The ink tool that was in hand before the eraser, so the Pencil's
    /// double-tap can give it back. Updated by every non-eraser `apply`.
    private var lastInkTool: MarkingTool = .redPen
    /// Whether the paper was in scroll mode when the highlighter took the
    /// touches. Leaving the highlighter puts that mode back: a teacher who was
    /// scrolling a paper before highlighting a line is still scrolling after,
    /// not suddenly holding a pen.
    private var wasPanModeBeforeBookmark = true
    /// The canvas undo/redo targets (most recently updated page).
    weak var canvas: PKCanvasView? {
        didSet {
            // The rail's undo buttons follow this canvas, which a page turn
            // and a student switch both change — the page chip alone cannot
            // see the latter. Posted on the next turn so the update lands
            // after the SwiftUI pass that handed the canvas over.
            guard canvas !== oldValue else { return }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .markingCanvasChanged, object: nil)
            }
        }
    }
    /// Paper commands wired up by the zoom scroller (page pager, zoom chips,
    /// scroll-to-question / scroll-to-bookmark).
    weak var pageCommands: PageCommands?

    private var inkInteractionEnabled: Bool {
        !isPanMode && !isBookmarkToolActive
    }

    init() {
        for tool in MarkingTool.allCases {
            if let stored = Self.storedStyle(for: tool) {
                inkStyles[tool] = stored
            } else {
                inkStyles[tool] = tool.defaultStyle
            }
        }
    }

    func style(for tool: MarkingTool) -> InkStyle {
        inkStyles[tool] ?? tool.defaultStyle
    }

    func setStyle(_ style: InkStyle, for tool: MarkingTool) {
        inkStyles[tool] = style
        Self.store(style, for: tool)
        guard selectedTool == tool else { return }
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.tool = tool.instrument(style)
        }
    }

    func register(_ canvas: PKCanvasView) {
        canvases.add(canvas)
        canvas.tool = selectedTool.instrument(style(for: selectedTool))
        canvas.isUserInteractionEnabled = inkInteractionEnabled
    }

    func apply(_ tool: MarkingTool) {
        // The eraser is a mode, not a pen: remembering it would make the
        // Pencil's double-tap toggle between two erasers.
        if tool != .eraser {
            lastInkTool = tool
        }
        selectedTool = tool
        isPanMode = false
        isBookmarkToolActive = false
        let instrument = tool.instrument(style(for: tool))
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.tool = instrument
            canvas.isUserInteractionEnabled = true
        }
    }

    /// Apple Pencil double-tap: put the eraser in hand, and put the ink tool
    /// back on the next tap. Panning and bookmarking own the page's touches,
    /// so a tap there is ignored rather than pulling the teacher out of them.
    /// Routed through `apply` so every registered canvas — and the rail —
    /// follows along.
    func pencilDoubleTapped() {
        guard !isPanMode, !isBookmarkToolActive else { return }
        apply(selectedTool == .eraser ? lastInkTool : .eraser)
    }

    /// The hardware entry point.
    ///
    /// UIKit delivers one physical double-tap to both delegate methods on
    /// iOS 17.5+ — measured 5 ms apart — and a tap can reach more than one
    /// canvas. Toggling on every delivery flipped to the eraser and straight
    /// back, which looked exactly like nothing happening. A hand cannot make
    /// two separate double-taps inside 200 ms, so the first wins and echoes
    /// are dropped. Living on the controller means one filter for the whole
    /// workspace, not one per canvas.
    private var lastPencilTap: TimeInterval = 0

    func handlePencilDoubleTap() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPencilTap > 0.2 else { return }
        lastPencilTap = now
        pencilDoubleTapped()
    }

    func setPanMode(_ enabled: Bool) {
        isPanMode = enabled
        if enabled {
            isBookmarkToolActive = false
        }
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.isUserInteractionEnabled = inkInteractionEnabled
        }
    }

    /// The highlight tool takes the page's touches so its overlays can be drawn
    /// and rearranged; the Pencil does both, so there is no mode to pick first.
    ///
    /// Putting the highlighter down restores the mode it interrupted. Leaving
    /// both flags false — the old behaviour — meant the Pencil drew instead of
    /// scrolling, so a teacher who tapped "highlight" and changed their mind
    /// found themselves inking the paper.
    func setBookmarkMode(_ enabled: Bool) {
        if enabled {
            wasPanModeBeforeBookmark = isPanMode
        }
        isBookmarkToolActive = enabled
        if enabled {
            isPanMode = false
        } else {
            isPanMode = wasPanModeBeforeBookmark
        }
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.isUserInteractionEnabled = inkInteractionEnabled
        }
    }

    // MARK: Remembering inks

    private static let styleKeyPrefix = "inkStyle."

    private static func storedStyle(for tool: MarkingTool) -> InkStyle? {
        guard let values = UserDefaults.standard.array(forKey: styleKeyPrefix + tool.rawValue)
                as? [Double], values.count == 5
        else { return nil }
        let style = InkStyle(
            color: UIColor(
                red: CGFloat(values[0]), green: CGFloat(values[1]),
                blue: CGFloat(values[2]), alpha: CGFloat(values[3])
            ),
            width: CGFloat(values[4]),
            isHighlighter: tool == .highlighter
        )
        return style
    }

    private static func store(_ style: InkStyle, for tool: MarkingTool) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        guard style.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
        UserDefaults.standard.set(
            [red, green, blue, alpha, style.width].map(Double.init),
            forKey: styleKeyPrefix + tool.rawValue
        )
    }

    func undo() {
        canvas?.undoManager?.undo()
    }

    func redo() {
        canvas?.undoManager?.redo()
    }
}

/// `PKCanvasView` never reports a change made on a *different* canvas holding
/// the same page's drawing (the feed shows one page in several question
/// crops), so each canvas broadcasts its settled drawing and listens for the
/// others. The page id is the object; the sender's token keeps a canvas from
/// re-applying its own echo.
extension Notification.Name {
    static let pageInkChanged = Notification.Name("pageInkChanged")
    /// A different canvas is now the undo/redo target — a page turn, or a
    /// fresh student opening on the page already on screen.
    static let markingCanvasChanged = Notification.Name("markingCanvasChanged")
}

/// PencilKit canvas layered over one page image. Persists strokes (debounced),
/// exposes the canvas to the tool controller, and watches completed strokes
/// for tick / cross mark gestures plus hand-written mark numbers.
struct CanvasPageView: UIViewRepresentable {
    let page: SubmissionPage
    let controller: CanvasToolController
    let onDrawingChanged: (Data) -> Void
    let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint, CGSize) -> Void
    /// A hand-written mark ("2", "2/3") read off the fresh ink once the
    /// teacher pauses. The box that held the strokes identifies the question.
    var onWrittenMark: (String, Double) -> Void = { _, _ in }
    /// Fires after ink is erased or undone: the centre of every tick still on
    /// the page, and the score boxes that were emptied. The mark is re-derived
    /// from that, so a deleted tick — or a deleted written score — takes its
    /// mark with it.
    var onTickInkChanged: (([CGPoint], Set<String>) -> Void)? = nil
    /// The red boxes on this page. Only ink written inside one of them is read
    /// as a score; a number anywhere else stays ordinary annotation.
    var scoreBoxes: [ScoreBox] = []
    /// The feed shows one page inside several question crops; fingers must
    /// keep scrolling them, so only a Pencil draws there. The whole-paper
    /// screen keeps the permissive behaviour.
    var fingerDrawing: Bool = true
    /// The slice of the page this view shows, as page fractions. A crop passes
    /// its band so the full-page canvas is clipped to the card — otherwise the
    /// canvas keeps its whole-page size and swallows every touch below it,
    /// which froze the feed's scrolling and the tool rail.
    var visibleBand: ClosedRange<Double>? = nil
    /// A finger tap on the page, in page-normalized coordinates. The canvas is
    /// the topmost view over the paper, so this is the one place a tap is
    /// guaranteed to arrive — overlays above or below it were not.
    var onFingerTap: ((CGPoint) -> Void)? = nil
    /// Apple Pencil double-tap flips between the eraser and the ink tool it
    /// replaced. Only the full-page marking canvas opts in; the feed's crops
    /// share this canvas and must stay inert.
    var pencilDoubleTapEnabled: Bool = false

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDrawingChanged: onDrawingChanged,
            onMarkGesture: onMarkGesture,
            onWrittenMark: onWrittenMark,
            scoreBoxes: scoreBoxes,
            onTickInkChanged: onTickInkChanged
        )
    }

    static func dismantleUIView(_ view: CanvasWindowView, coordinator: Coordinator) {
        coordinator.flushPendingSave()
    }

    func makeUIView(context: Context) -> CanvasWindowView {
        let window = CanvasWindowView()
        let canvas = window.canvas
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // The outer PageZoomScroller owns panning and zooming; the canvas
        // must never intercept those gestures for its own (no-op) scrolling.
        canvas.isScrollEnabled = false
        canvas.alwaysBounceVertical = false
        // Hardware stays pencil-only: the Pencil marks, fingers navigate —
        // the model the whole app is built around. The simulator and the Mac
        // "Designed for iPad" runtime have no pencil at all, so there mouse
        // input draws (and `-allowAnyInput` forces the same on a device).
        let anyInput = ProcessInfo.processInfo.arguments.contains("-allowAnyInput")
        #if targetEnvironment(simulator)
        canvas.drawingPolicy = (fingerDrawing || anyInput) ? .anyInput : .pencilOnly
        #else
        canvas.drawingPolicy = anyInput ? .anyInput : .pencilOnly
        #endif
        canvas.tool = controller.selectedTool.pkTool
        canvas.isUserInteractionEnabled = !controller.isPanMode && !controller.isBookmarkToolActive
        controller.register(canvas)
        window.onFingerTap = onFingerTap
        window.onPencilDoubleTap = { [weak controller] in controller?.handlePencilDoubleTap() }
        window.allowsPencilDoubleTap = pencilDoubleTapEnabled

        if let pending = controller.pendingDrawings[page.id] {
            canvas.drawing = pending.drawing
        } else if let data = page.pkDrawingData, let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }
        canvas.delegate = context.coordinator

        context.coordinator.canvas = canvas
        context.coordinator.controller = controller
        context.coordinator.pageID = page.id
        context.coordinator.primeStrokeCounts()
        context.coordinator.startObservingInk(pageID: page.id)
        window.pageSize = CGSize(width: page.width, height: page.height)
        window.visibleBand = visibleBand
        window.setNeedsLayout()
        return window
    }

    func updateUIView(_ window: CanvasWindowView, context: Context) {
        window.onFingerTap = onFingerTap
        // View reuse is the leak this closes: a crop reusing the marking
        // canvas's window must not keep answering the Pencil.
        window.onPencilDoubleTap = { [weak controller] in controller?.handlePencilDoubleTap() }
        window.allowsPencilDoubleTap = pencilDoubleTapEnabled
        let canvas = window.canvas
        canvas.tool = controller.selectedTool.pkTool
        canvas.isUserInteractionEnabled = !controller.isPanMode && !controller.isBookmarkToolActive
        controller.canvas = canvas
        context.coordinator.onWrittenMark = onWrittenMark
        context.coordinator.onTickInkChanged = onTickInkChanged
        context.coordinator.updateScoreBoxes(scoreBoxes, in: canvas)
        let size = CGSize(width: page.width, height: page.height)
        if window.pageSize != size || window.visibleBand != visibleBand {
            window.pageSize = size
            window.visibleBand = visibleBand
            window.setNeedsLayout()
        }
        if context.coordinator.pageID != page.id {
            context.coordinator.pageID = page.id
            context.coordinator.replaceDrawing(with: page.pkDrawingData, in: canvas)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let onDrawingChanged: (Data) -> Void
        let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint, CGSize) -> Void
        var onWrittenMark: (String, Double) -> Void
        /// Ticks still on the page after an erase (by page-normalized centre),
        /// plus the score boxes that no longer hold ink.
        var onTickInkChanged: (([CGPoint], Set<String>) -> Void)?
        /// The page's score boxes, in page-normalized coordinates. Refreshed
        /// by `updateUIView` — an anchor can move.
        var scoreBoxes: [ScoreBox]
        weak var canvas: PKCanvasView?
        weak var controller: CanvasToolController?
        var pageID: UUID?
        /// Identifies the sender when broadcasting ink, so a canvas can ignore
        /// the echo of its own drawing.
        private let inkToken = UUID()
        private var inkObserver: NSObjectProtocol?
        private var isInking = false
        private var saveWorkItem: DispatchWorkItem?
        private var saveRevision = 0
        var previousStrokeCount = 0
        /// Strokes up to this index have already settled a mark. A tick is
        /// counted the moment its stroke lands, so its later "still growing"
        /// notifications must not count it a second time.
        private var settledStrokeCount = 0
        private var pendingStrokes: [[CGPoint]] = []
        private var gestureWorkItem: DispatchWorkItem?
        /// Every stroke since the last settled decision — the teacher may be
        /// mid-number ("1", then "0"), so writing is judged whole after a
        /// quiet period, unlike gestures which fire per mark.
        private var numberStrokes: [[CGPoint]] = []
        private var numberWorkItem: DispatchWorkItem?
        /// Strokes already handed to the gesture/number readers, plus how far
        /// the newest stroke had been drawn at that moment. Tracking the growth
        /// (not just the count) is what lets a stroke be re-read after a pause
        /// in the middle of it — a pen that hesitates while writing "2" used to
        /// latch the half-drawn stroke as "already harvested", so the finished
        /// digit was never looked at. That was the tick that sometimes did not
        /// register and the score that sometimes vanished.
        private var harvestedStrokeCount = 0
        private var harvestedTailPoints = -1
        /// Strokes (by index in the drawing) that have already produced a
        /// tick or a cross. A burst can be looked at more than once — once
        /// mid-stroke, once when the pen lifts — and a tick must only ever
        /// count once.
        private var decidedStrokes: Set<Int> = []
        /// Score boxes that held ink at the last look. A box that had a number
        /// and now has none is a written score the teacher erased.
        private var boxesWithInk: Set<String> = []
        /// The last stroke that was not a mark on its own, kept so the next
        /// stroke can pair with it into a two-stroke V. Cleared as soon as a
        /// decision is made.
        private var pairCandidate: (points: [CGPoint], at: Date)?
        private var harvestWorkItem: DispatchWorkItem?
        /// Debounces the tick recount that follows an erase.
        private var repairWorkItem: DispatchWorkItem?
        /// When the ink last changed. Quiet time, not the tool callbacks, is
        /// how a stroke is known to be finished: `canvasViewDidEndUsingTool`
        /// fires for a Pencil but not always for a mouse or an interrupted
        /// stroke.
        private var lastInkChangeAt = Date.distantPast
        private static let quietInterval: TimeInterval = 0.9

        init(
            onDrawingChanged: @escaping (Data) -> Void,
            onMarkGesture: @escaping (MarkGestureClassifier.Verdict, CGPoint, CGSize) -> Void,
            onWrittenMark: @escaping (String, Double) -> Void,
            scoreBoxes: [ScoreBox],
            onTickInkChanged: (([CGPoint], Set<String>) -> Void)? = nil
        ) {
            self.onDrawingChanged = onDrawingChanged
            self.onMarkGesture = onMarkGesture
            self.onWrittenMark = onWrittenMark
            self.scoreBoxes = scoreBoxes
            self.onTickInkChanged = onTickInkChanged
        }

        func updateScoreBoxes(_ boxes: [ScoreBox], in canvas: PKCanvasView) {
            guard scoreBoxes != boxes else { return }
            scoreBoxes = boxes
            boxesWithInk = inkedBoxes(in: canvas)
        }

        deinit {
            if let inkObserver {
                NotificationCenter.default.removeObserver(inkObserver)
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let count = canvasView.drawing.strokes.count
            lastInkChangeAt = Date()
            if count < previousStrokeCount || count < settledStrokeCount {
                // Erasing (or undo) resets the pending gesture and any
                // half-written number.
                let currentBoxesWithInk = inkedBoxes(in: canvasView)
                let emptied = boxesWithInk.subtracting(currentBoxesWithInk)
                boxesWithInk = currentBoxesWithInk
                pendingStrokes.removeAll()
                gestureWorkItem?.cancel()
                numberStrokes.removeAll()
                numberWorkItem?.cancel()
                settledStrokeCount = count
                harvestedStrokeCount = count
                harvestedTailPoints = -1
                decidedStrokes = decidedStrokes.filter { $0 < count }
                pairCandidate = nil
                scheduleTickRepair(of: canvasView, emptiedBoxes: emptied)
            }
            previousStrokeCount = count
            scheduleSave(of: canvasView)
            // PencilKit reports the stroke growing but not always that it has
            // lifted, so quiet time is the second, reliable "stroke finished"
            // signal. Without it a tick could sit unread on the page.
            scheduleHarvest(of: canvasView)
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            isInking = true
            // Undo/redo follows the canvas the teacher is actually writing on.
            controller?.canvas = canvasView
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            isInking = false
            harvestWorkItem?.cancel()
            // A finished stroke has always grown since any mid-stroke pause
            // harvest, so this reads it and decides straight away.
            harvestLastStroke(in: canvasView, penLifted: true)
        }

        // MARK: Persisting ink

        /// PencilKit notifies on every touch sample, but the drawing only needs
        /// to reach disk (and the page's twin canvases) once the teacher
        /// pauses. Archiving the whole page on each sample was the hitch the
        /// pen felt on iPad, so the encode runs off the main thread on a
        /// value copy of the drawing taken here.
        private func scheduleSave(of canvasView: PKCanvasView) {
            saveWorkItem?.cancel()
            let drawing = canvasView.drawing
            saveRevision += 1
            let revision = saveRevision
            let pageID = pageID
            let controller = controller
            if let pageID {
                controller?.pendingDrawings[pageID] = .init(drawing: drawing, source: inkToken, revision: revision)
            }
            let save = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.saveWorkItem = nil
                Self.encodeQueue.async {
                    let signature = InkSignature(drawing)
                    let data = drawing.dataRepresentation()
                    DispatchQueue.main.async {
                        guard self.saveRevision == revision else { return }
                        if let pageID, let controller {
                            guard let pending = controller.pendingDrawings[pageID],
                                  pending.source == self.inkToken, pending.revision == revision
                            else { return }
                            controller.pendingDrawings[pageID] = nil
                        }
                        self.onDrawingChanged(data)
                        self.broadcastInk(data, signature: signature)
                    }
                }
            }
            saveWorkItem = save
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: save)
        }

        func flushPendingSave() {
            // The outgoing page may be dismantled before its debounce fires.
            // Start the encode now and let it finish for that same page.
            guard let save = saveWorkItem else { return }
            save.perform()
            save.cancel()
        }

        private static let encodeQueue = DispatchQueue(
            label: "hk.edu.ssc.ink-encode",
            qos: .utility
        )

        /// Reads the newest stroke once the pen stops moving. This is the
        /// backstop for the tool's end callback, which mouse input on the Mac
        /// and an interrupted stroke can both skip. It fires short of the
        /// quiet threshold on purpose: the decision waits for quiet, the
        /// *reading* does not, so a pause mid-glyph is followed up by the next
        /// harvest instead of being the last word on the stroke.
        private func scheduleHarvest(of canvasView: PKCanvasView) {
            harvestWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView else { return }
                let quiet = Date().timeIntervalSince(self.lastInkChangeAt)
                self.harvestLastStroke(in: canvasView, penLifted: quiet >= Self.quietInterval)
            }
            harvestWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        // MARK: Cross-canvas ink

        /// What "the same drawing" means, cheaply: how many strokes it holds,
        /// how many points they carry, and how big the newest one is. A real
        /// edit always moves one of those — a stroke lands, grows, is undone
        /// or erased — and reading them costs a handful of property reads,
        /// where the old check serialised the whole page to bytes on every
        /// ink broadcast just to decide whether there was anything to apply.
        private final class InkSignature: NSObject {
            private let strokes: Int
            private let points: Int
            private let tailBounds: CGRect

            init(_ drawing: PKDrawing) {
                let all = drawing.strokes
                strokes = all.count
                points = all.reduce(0) { $0 + $1.path.count }
                tailBounds = all.last?.renderBounds ?? .null
            }

            override func isEqual(_ object: Any?) -> Bool {
                guard let other = object as? InkSignature else { return false }
                return strokes == other.strokes
                    && points == other.points
                    && tailBounds == other.tailBounds
            }

            override var hash: Int { strokes &* 31 &+ points }
        }

        /// The feed can show the same page in several question crops. A stroke
        /// drawn in one belongs to the page, so every other live crop of that
        /// page has to redraw too.
        func startObservingInk(pageID: UUID) {
            guard inkObserver == nil else { return }
            inkObserver = NotificationCenter.default.addObserver(
                forName: .pageInkChanged,
                object: pageID,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let canvas = self.canvas,
                      !self.isInking,
                      let source = note.userInfo?["source"] as? UUID,
                      source != self.inkToken,
                      let data = note.userInfo?["data"] as? Data
                else { return }
                // A canvas broadcasts the signature of the exact drawing it
                // encoded, so most of these never touch the bytes at all.
                // Scribble commits post a bare `data`; they are decoded here
                // only because they have to be applied anyway.
                if let signature = note.userInfo?["signature"] as? InkSignature {
                    guard signature != InkSignature(canvas.drawing) else { return }
                    self.replaceDrawing(with: data, in: canvas)
                    return
                }
                guard let drawing = try? PKDrawing(data: data),
                      InkSignature(drawing) != InkSignature(canvas.drawing)
                else { return }
                self.replaceDrawing(with: drawing, in: canvas)
            }
        }

        private func broadcastInk(_ data: Data, signature: InkSignature) {
            guard let pageID else { return }
            NotificationCenter.default.post(
                name: .pageInkChanged,
                object: pageID,
                userInfo: ["data": data, "source": inkToken, "signature": signature]
            )
        }

        func replaceDrawing(with data: Data?, in canvas: PKCanvasView) {
            let drawing = data.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
            replaceDrawing(with: drawing, in: canvas)
        }

        func replaceDrawing(with drawing: PKDrawing, in canvas: PKCanvasView) {
            saveWorkItem?.cancel()
            saveWorkItem = nil
            saveRevision += 1
            if let pageID, controller?.pendingDrawings[pageID]?.source == inkToken {
                controller?.pendingDrawings[pageID] = nil
            }
            gestureWorkItem?.cancel()
            numberWorkItem?.cancel()
            harvestWorkItem?.cancel()
            pendingStrokes.removeAll()
            numberStrokes.removeAll()
            canvas.drawing = drawing
            previousStrokeCount = drawing.strokes.count
            settledStrokeCount = drawing.strokes.count
            harvestedStrokeCount = drawing.strokes.count
            harvestedTailPoints = -1
            decidedStrokes.removeAll()
            pairCandidate = nil
            boxesWithInk = inkedBoxes(in: canvas)
        }

        /// After ink goes away, recount the ticks that are left: the score is
        /// the number of ticks on the page, so erasing one has to lower it.
        private func scheduleTickRepair(of canvasView: PKCanvasView, emptiedBoxes: Set<String>) {
            repairWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView, let onTickInkChanged else { return }
                let bounds = canvasView.bounds.size
                let points = canvasView.drawing.strokes.map {
                    $0.path.interpolatedPoints(by: .distance(4)).map(\.location)
                }
                let centres = MarkGestureClassifier.tickCentres(in: points).map {
                    CGPoint(
                        x: min(max($0.x / max(bounds.width, 1), 0), 1),
                        y: min(max($0.y / max(bounds.height, 1), 0), 1)
                    )
                }
                MarkingLog.debug("MARK-REPAIR ticks=\(centres.count) emptied=\(emptiedBoxes.count)")
                onTickInkChanged(centres, emptiedBoxes)
            }
            repairWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        /// Which score boxes hold ink right now.
        private func inkedBoxes(in canvasView: PKCanvasView) -> Set<String> {
            let strokes = canvasView.drawing.strokes
            guard !scoreBoxes.isEmpty, !strokes.isEmpty else { return [] }
            let size = canvasView.bounds.size
            var filled = Set<String>()
            for box in scoreBoxes {
                let rect = CGRect(
                    x: box.rect.minX * size.width,
                    y: box.rect.minY * size.height,
                    width: box.rect.width * size.width,
                    height: box.rect.height * size.height
                ).insetBy(dx: -8, dy: -8)
                if strokes.contains(where: { $0.renderBounds.intersects(rect) }) {
                    filled.insert(box.questionRef)
                }
            }
            return filled
        }

        /// Called once the canvas has loaded its page drawing: everything in
        /// it is old ink, not a fresh gesture.
        func primeStrokeCounts() {
            guard let canvas else { return }
            previousStrokeCount = canvas.drawing.strokes.count
            settledStrokeCount = previousStrokeCount
            harvestedStrokeCount = previousStrokeCount
            harvestedTailPoints = -1
            decidedStrokes.removeAll()
            pairCandidate = nil
            boxesWithInk = inkedBoxes(in: canvas)
        }

        // MARK: Tick / cross gesture watch

        /// Reads the strokes that arrived since the last settled decision.
        ///
        /// Only finished strokes are sampled — never the live pen path — so
        /// drawing stays smooth, and a tick settles the instant the pen lifts.
        /// That is what makes three quick ticks count as three marks instead
        /// of collapsing into one batched (and often unreadable) gesture.
        ///
        /// The newest stroke is re-read every time it grows. A stroke paused
        /// halfway (the top of a "2", the short arm of a tick) is not the
        /// finished glyph, and treating it as read was how ink went missing.
        private func harvestLastStroke(in canvasView: PKCanvasView, penLifted: Bool) {
            let strokes = canvasView.drawing.strokes
            let tailPoints = strokes.last?.path.count ?? 0
            guard InkHarvest.shouldReRead(
                strokes: strokes.count,
                tailPoints: tailPoints,
                harvestedStrokes: harvestedStrokeCount,
                harvestedTailPoints: harvestedTailPoints
            ) else { return }
            harvestedStrokeCount = strokes.count
            harvestedTailPoints = tailPoints

            let fresh = strokes.suffix(max(strokes.count - settledStrokeCount, 1))
            // One entry per stroke, in order: the burst classifier reports
            // decisions by stroke index, so dropping a too-short stroke here
            // would shift every decision onto the wrong stroke.
            pendingStrokes = fresh.map {
                $0.path.interpolatedPoints(by: .distance(4)).map(\.location)
            }
            guard !pendingStrokes.isEmpty else { return }

            // The pen is up: every stroke that arrived since the last mark is
            // judged now, one by one. Settling only the newest stroke was why
            // a burst of quick ticks counted once — the earlier ones were
            // skipped over and never looked at again.
            if penLifted {
                settleBurst(in: canvasView)
                scheduleNumberEvaluation(penLifted: true)
                return
            }

            scheduleGestureEvaluation(penLifted: false)
            scheduleNumberEvaluation(penLifted: false)
        }

        /// Classifies every unsettled stroke, oldest first, and hands the
        /// leftovers to the number reader.
        ///
        /// Each stroke is tried on its own before pairing, because a teacher
        /// drawing three ticks quickly produces three separate one-stroke
        /// ticks; a two-stroke V is only considered when a stroke is not a
        /// tick by itself.
        private func settleBurst(in canvas: PKCanvasView) {
            let points = pendingStrokes
            guard !points.isEmpty else { return }
            // Stroke indices are absolute, so a stroke judged once is never
            // judged again as more ink arrives — that is what stops a burst
            // settling, then re-settling, the same tick.
            let base = canvas.drawing.strokes.count - points.count
            var consumed = Set<Int>()
            var index = 0
            while index < points.count {
                let absolute = base + index
                if decidedStrokes.contains(absolute) {
                    consumed.insert(index)
                    index += 1
                    continue
                }
                let single = points[index]

                if MarkGestureClassifier.classify(strokes: [single]) == .tick {
                    consumed.insert(index)
                    decidedStrokes.insert(absolute)
                    settle(.tick, strokes: [single], in: canvas)
                    index += 1
                    continue
                }

                if index + 1 < points.count, !decidedStrokes.contains(absolute + 1) {
                    let pair = [single, points[index + 1]]
                    if let verdict = pairedVerdict(single, points[index + 1]) {
                        consumed.insert(index)
                        consumed.insert(index + 1)
                        decidedStrokes.insert(absolute)
                        decidedStrokes.insert(absolute + 1)
                        pairCandidate = nil
                        settle(verdict, strokes: pair, in: canvas)
                        index += 2
                        continue
                    }
                }

                // A V is two strokes with a pen lift between them: the second
                // arm pairs with the one just before it, if it is recent
                // enough to belong to the same mark.
                if let candidate = pairCandidate,
                   Date().timeIntervalSince(candidate.at) < 1.5 {
                    if let verdict = pairedVerdict(candidate.points, single) {
                        consumed.insert(index)
                        decidedStrokes.insert(absolute)
                        pairCandidate = nil
                        settle(verdict, strokes: [candidate.points, single], in: canvas)
                        index += 1
                        continue
                    }
                }

                pairCandidate = (single, Date())
                index += 1
            }

            // Ink that was not a mark is a possible written number — a "2"
            // drawn as four strokes must survive the ticks beside it.
            for (offset, stroke) in points.enumerated() where !consumed.contains(offset) {
                numberStrokes.append(stroke)
            }
            settledStrokeCount = canvas.drawing.strokes.count
            harvestedStrokeCount = canvas.drawing.strokes.count
            pendingStrokes.removeAll()
        }

        /// What two strokes drawn together mean: a V tick reads as one joined
        /// gesture, a cross as two strokes that meet in the middle. Judging the
        /// pair by intersection alone made a digit's own strokes look like a
        /// tick.
        private func pairedVerdict(
            _ first: [CGPoint],
            _ second: [CGPoint]
        ) -> MarkGestureClassifier.Verdict? {
            if MarkGestureClassifier.classify(joined: first, second) == .tick {
                return .tick
            }
            if MarkGestureClassifier.isCross(first, second) {
                return .cross
            }
            return nil
        }

        private func settle(
            _ verdict: MarkGestureClassifier.Verdict,
            strokes: [[CGPoint]],
            in canvas: PKCanvasView
        ) {
            let center = MarkGestureClassifier.center(of: strokes)
            let bounds = canvas.bounds.size
            let normalized = CGPoint(
                x: min(max(center.x / max(bounds.width, 1), 0), 1),
                y: min(max(center.y / max(bounds.height, 1), 0), 1)
            )
            onMarkGesture(verdict, normalized, bounds)
            MarkingLog.debug("MARK-DECISION verdict=\(verdict) at=\(normalized.x),\(normalized.y)")
        }

        private func scheduleGestureEvaluation(penLifted: Bool, attempt: Int = 0) {
            gestureWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let canvas else { return }
                // Still writing — the stroke is not a mark yet, and judging a
                // half-drawn one is how a digit got settled as a tick. Wait for
                // quiet, but never drop the decision: a tick that has been
                // lifted and then ignored is exactly what the teacher reports
                // as "it didn't register".
                if !penLifted, attempt < 6,
                   Date().timeIntervalSince(self.lastInkChangeAt) < Self.quietInterval {
                    self.scheduleGestureEvaluation(penLifted: penLifted, attempt: attempt + 1)
                    return
                }
                guard !self.pendingStrokes.isEmpty else { return }
                self.settleBurst(in: canvas)
                self.scheduleNumberEvaluation(penLifted: penLifted)
            }
            gestureWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }

        // MARK: Written-number watch

        /// After the teacher pauses (longer than the gesture debounce —
        /// writing "1", "0" takes a beat between digits), the fresh ink is
        /// read as a possible mark number — but only if it was written in one
        /// of the page's score boxes. A number anywhere else is annotation:
        /// the recogniser is not even asked, so a scribbled "3" beside a
        /// worked line can never silently award three marks.
        private func scheduleNumberEvaluation(penLifted: Bool, attempt: Int = 0) {
            numberWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let canvas else { return }
                // The number is read only once the pen has stopped: "1" then
                // "0" is 10, and half of it is not a mark. Never dropped,
                // though — a score that was written should be read.
                if !penLifted, attempt < 6,
                   Date().timeIntervalSince(self.lastInkChangeAt) < Self.quietInterval {
                    self.scheduleNumberEvaluation(penLifted: penLifted, attempt: attempt + 1)
                    return
                }
                // A quick teacher writes box A and then box B before the
                // first number has even been read. Keeping one flat buffer
                // made those two digits a single number: OCR saw "12" and
                // settled only one box. Group the buffer by the box each
                // stroke belongs to and read every box on its own.
                let groups = self.numberGroups(numberStrokes, in: canvas)
                numberStrokes.removeAll()
                guard !groups.isEmpty else { return }
                MarkingLog.debug("MARK-NUMBER-EVAL groups=\(groups.count)")
                Task { [weak self] in
                    for (box, strokes) in groups {
                        let read = await WrittenMarkRecognizer.recognize(strokes)
                        MarkingLog.debug("MARK-NUMBER-RESULT \(box.questionRef) \(read.map { "\($0.mark)" } ?? "nil")")
                        guard let candidate = read else { continue }
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            MarkingLog.debug("MARK-WRITTEN \(box.questionRef) value=\(candidate.mark)")
                            self.onWrittenMark(box.questionRef, candidate.mark)
                        }
                    }
                }
            }
            numberWorkItem = work
            // Fast enough to feel immediate, long enough that the digits of a
            // two-stroke number ("2.5") arrive before it is read.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }

        /// Splits buffered strokes by the score box each one was written in.
        /// A stroke with no box nearby is annotation, not a mark, and is
        /// dropped rather than letting it contaminate a real digit.
        private func numberGroups(
            _ strokes: [[CGPoint]],
            in canvas: PKCanvasView
        ) -> [(ScoreBox, [[CGPoint]])] {
            guard !scoreBoxes.isEmpty else { return [] }
            let size = canvas.bounds.size
            guard size.width > 1, size.height > 1 else { return [] }
            var groups: [String: (ScoreBox, [[CGPoint]])] = [:]
            for stroke in strokes {
                guard let box = box(for: stroke, pageSize: size) else { continue }
                if groups[box.questionRef] == nil {
                    groups[box.questionRef] = (box, [])
                }
                groups[box.questionRef]?.1.append(stroke)
            }
            return groups.values.sorted { $0.0.rect.minY < $1.0.rect.minY }
        }

        private func box(for stroke: [CGPoint], pageSize: CGSize) -> ScoreBox? {
            guard let minX = stroke.map(\.x).min(),
                  let maxX = stroke.map(\.x).max(),
                  let minY = stroke.map(\.y).min(),
                  let maxY = stroke.map(\.y).max() else { return nil }
            let center = CGPoint(
                x: ((minX + maxX) / 2) / pageSize.width,
                y: ((minY + maxY) / 2) / pageSize.height
            )
            return ScoreBox.nearest(to: center, in: scoreBoxes)
        }
    }
}

/// A clipping window around a full-page PencilKit canvas.
///
/// The canvas has to stay page-sized: ink is stored in page-image coordinates
/// so a stroke means the same thing on the paper, in a question crop and in
/// the exported PDF. But when only a thin band of that page is on screen (the
/// question feed), the canvas's own frame must not be page-sized too —
/// hit-testing follows the frame, and a card's canvas used to cover the cards
/// below it, the feed's scrolling and the tool rail. This view keeps the
/// page-sized canvas inside a window the size of the band and clips both the
/// drawing and the touches.
final class CanvasWindowView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    let canvas = PKCanvasView()

    /// A finger tap, in page-normalized coordinates.
    var onFingerTap: ((CGPoint) -> Void)?
    /// The Pencil's double-tap, forwarded to the tool controller by the view
    /// that mounted this window.
    var onPencilDoubleTap: (() -> Void)?
    /// Only the full-page marking canvas turns this on; a crop shares the
    /// canvas but not the gesture.
    var allowsPencilDoubleTap = false
    private var pencilInteraction: UIPencilInteraction?

    /// The system preference decides what a double-tap means. The two
    /// switch actions are ours to honour; the palette, ink attributes and
    /// "ignore" belong to the system, and any future case defaults to no
    /// action rather than guessing.
    static func flipsTool(for action: UIPencilPreferredAction) -> Bool {
        switch action {
        case .switchEraser, .switchPrevious:
            true
        default:
            false
        }
    }

    var pageSize: CGSize = .zero {
        didSet {
            guard oldValue != pageSize else { return }
            setNeedsLayout()
        }
    }

    /// Page fractions the window shows. Nil shows the whole page.
    var visibleBand: ClosedRange<Double>? {
        didSet {
            guard oldValue != visibleBand else { return }
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        addSubview(canvas)

        // One tap recogniser for the whole page: a box tap, a tick tap and
        // anything else a finger means all start here. Pencil strokes are
        // untouched — the recogniser takes fingers only.
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleFingerTap(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)

        // On the canvas itself, not the window. The canvas is the view under
        // the Pencil, and it is the one PencilKit is already managing; an
        // interaction on an ancestor is not the one UIKit picks here.
        // Left inert until a view opts in.
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        canvas.addInteraction(pencil)
        self.pencilInteraction = pencil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        handlePencilTap()
    }

    /// iOS 17.5 and later. UIKit calls this instead of the older method when
    /// both exist, so the toggle has to live in one place.
    @available(iOS 17.5, *)
    func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveTap tap: UIPencilInteraction.Tap
    ) {
        handlePencilTap()
    }

    private func handlePencilTap() {
        if ProcessInfo.processInfo.arguments.contains("-logPencil") {
            NSLog(
                "PENCIL tap enabled=%d pref=%d",
                allowsPencilDoubleTap ? 1 : 0,
                UIPencilInteraction.preferredTapAction.rawValue
            )
        }
        guard allowsPencilDoubleTap,
              Self.flipsTool(for: UIPencilInteraction.preferredTapAction)
        else { return }
        onPencilDoubleTap?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard ProcessInfo.processInfo.arguments.contains("-logPencil") else { return }
        NSLog(
            "PENCIL installed pref=%d canvasInteractions=%d",
            UIPencilInteraction.preferredTapAction.rawValue,
            canvas.interactions.filter { $0 is UIPencilInteraction }.count
        )
    }

    @objc private func handleFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard pageSize.width > 1, pageSize.height > 1 else { return }
        let point = recognizer.location(in: canvas)
        onFingerTap?(CGPoint(
            x: point.x / pageSize.width,
            y: point.y / pageSize.height
        ))
    }

    required init?(coder: NSCoder) {
        fatalError("not supported")
    }

    /// Fill whatever SwiftUI proposes — a bare `UIView` reports a zero
    /// intrinsic size, which would leave the canvas with no area.
    override func sizeThatFits(_ size: CGSize) -> CGSize { size }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard pageSize.width > 1, pageSize.height > 1, bounds.width > 1 else { return }
        let scale = bounds.width / pageSize.width
        let scaledHeight = pageSize.height * scale

        // Size the canvas in page coordinates, then scale it to the window's
        // width. Its centre is placed so the visible band starts at the
        // window's top edge.
        canvas.transform = .identity
        canvas.frame = CGRect(origin: .zero, size: pageSize)
        canvas.transform = CGAffineTransform(scaleX: scale, y: scale)
        let top = visibleBand?.lowerBound ?? 0
        canvas.center = CGPoint(
            x: bounds.midX,
            y: scaledHeight / 2 - CGFloat(top) * scaledHeight
        )
    }
}

/// Whether freshly reported ink is worth another look.
///
/// Two ways ink is new: a stroke landed since the last settled decision, or the
/// newest stroke grew. The second is the one that used to be missed — a pause
/// in the middle of a "2" read the half-drawn stroke, marked it as read, and
/// then ignored the finished digit entirely. That is why a tick or a written
/// score registered "sometimes".
enum InkHarvest {
    static func shouldReRead(
        strokes: Int,
        tailPoints: Int,
        harvestedStrokes: Int,
        harvestedTailPoints: Int
    ) -> Bool {
        strokes > harvestedStrokes || tailPoints > harvestedTailPoints
    }
}

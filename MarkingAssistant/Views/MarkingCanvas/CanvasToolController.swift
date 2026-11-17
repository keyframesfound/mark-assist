import PencilKit
import SwiftUI

/// Marking instruments offered in the floating tool strip.
enum MarkingTool: String, CaseIterable, Identifiable {
    case redPen, bluePen, highlighter, eraser

    var id: String { rawValue }

    var pkTool: PKTool {
        switch self {
        case .redPen:
            // The guidelines' deep red ink (#7D201D) — matches MAInk.pen. The
            // canvas draws in page-image coordinates and is scaled down to the
            // screen, so the width is sized to land at ~3pt on glass.
            PKInkingTool(.pen, color: UIColor(red: 0.490, green: 0.125, blue: 0.114, alpha: 1), width: 4.5)
        case .bluePen:
            PKInkingTool(.pen, color: UIColor(red: 0.16, green: 0.35, blue: 0.7, alpha: 1), width: 4.5)
        case .highlighter:
            PKInkingTool(.marker, color: UIColor(red: 1.0, green: 0.84, blue: 0.15, alpha: 0.45), width: 26)
        case .eraser:
            PKEraserTool(.vector)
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
    @Published var isPanMode = true
    /// Bookmark tool: the paper's overlays take over touches so the teacher
    /// can drag out review rectangles; ink input is suspended.
    @Published var isBookmarkToolActive = false
    /// Every page's canvas, weakly held so student switches clean up.
    /// Interaction and tool state must apply to ALL of them — enabling only
    /// the last-registered canvas left earlier pages un-inkable.
    private let canvases = NSHashTable<AnyObject>.weakObjects()
    /// The canvas undo/redo targets (most recently updated page).
    weak var canvas: PKCanvasView?
    /// Paper commands wired up by the zoom scroller (page pager, zoom chips,
    /// scroll-to-question / scroll-to-bookmark).
    weak var pageCommands: PageCommands?

    private var inkInteractionEnabled: Bool {
        !isPanMode && !isBookmarkToolActive
    }

    func register(_ canvas: PKCanvasView) {
        canvases.add(canvas)
        canvas.tool = selectedTool.pkTool
        canvas.isUserInteractionEnabled = inkInteractionEnabled
    }

    func apply(_ tool: MarkingTool) {
        selectedTool = tool
        isPanMode = false
        isBookmarkToolActive = false
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.tool = tool.pkTool
            canvas.isUserInteractionEnabled = true
        }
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

    func setBookmarkMode(_ enabled: Bool) {
        isBookmarkToolActive = enabled
        if enabled {
            isPanMode = false
        }
        for case let canvas as PKCanvasView in canvases.allObjects {
            canvas.isUserInteractionEnabled = inkInteractionEnabled
        }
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
    /// teacher pauses — Vision reads the value, the nearest question takes it.
    var onWrittenMark: (Double, CGPoint, CGSize) -> Void = { _, _, _ in }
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

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDrawingChanged: onDrawingChanged,
            onMarkGesture: onMarkGesture,
            onWrittenMark: onWrittenMark,
            scoreBoxes: scoreBoxes
        )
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
        // On real iPad hardware only Apple Pencil draws so fingers scroll pages
        // (plan §5.3). The simulator and the Mac "Designed for iPad" runtime
        // have no pencil — mouse input draws unless the teacher toggles pan.
        let anyInput = ProcessInfo.processInfo.arguments.contains("-allowAnyInput")
        #if targetEnvironment(simulator)
        canvas.drawingPolicy = (fingerDrawing || anyInput) ? .anyInput : .pencilOnly
        #else
        canvas.drawingPolicy = anyInput ? .anyInput : .pencilOnly
        #endif
        canvas.tool = controller.selectedTool.pkTool
        canvas.isUserInteractionEnabled = !controller.isPanMode && !controller.isBookmarkToolActive
        controller.register(canvas)
        canvas.delegate = context.coordinator

        if let data = page.pkDrawingData, let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }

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
        let canvas = window.canvas
        canvas.tool = controller.selectedTool.pkTool
        canvas.isUserInteractionEnabled = !controller.isPanMode && !controller.isBookmarkToolActive
        controller.canvas = canvas
        context.coordinator.scoreBoxes = scoreBoxes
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
        let onWrittenMark: (Double, CGPoint, CGSize) -> Void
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

        init(
            onDrawingChanged: @escaping (Data) -> Void,
            onMarkGesture: @escaping (MarkGestureClassifier.Verdict, CGPoint, CGSize) -> Void,
            onWrittenMark: @escaping (Double, CGPoint, CGSize) -> Void,
            scoreBoxes: [ScoreBox]
        ) {
            self.onDrawingChanged = onDrawingChanged
            self.onMarkGesture = onMarkGesture
            self.onWrittenMark = onWrittenMark
            self.scoreBoxes = scoreBoxes
        }

        deinit {
            if let inkObserver {
                NotificationCenter.default.removeObserver(inkObserver)
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            saveWorkItem?.cancel()
            let data = canvasView.drawing.dataRepresentation()
            let save = DispatchWorkItem { [weak self, onDrawingChanged] in
                self?.broadcastInk(data)
                onDrawingChanged(data)
            }
            saveWorkItem = save
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: save)

            watchForMarkGestures(in: canvasView)
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            isInking = true
            // Undo/redo follows the canvas the teacher is actually writing on.
            controller?.canvas = canvasView
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            isInking = false
        }

        // MARK: Cross-canvas ink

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
                      let data = note.userInfo?["data"] as? Data,
                      data != canvas.drawing.dataRepresentation()
                else { return }
                self.replaceDrawing(with: data, in: canvas)
            }
        }

        private func broadcastInk(_ data: Data) {
            guard let pageID else { return }
            NotificationCenter.default.post(
                name: .pageInkChanged,
                object: pageID,
                userInfo: ["data": data, "source": inkToken]
            )
        }

        func replaceDrawing(with data: Data?, in canvas: PKCanvasView) {
            saveWorkItem?.cancel()
            gestureWorkItem?.cancel()
            numberWorkItem?.cancel()
            pendingStrokes.removeAll()
            numberStrokes.removeAll()
            let drawing = data.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
            canvas.drawing = drawing
            previousStrokeCount = drawing.strokes.count
            settledStrokeCount = drawing.strokes.count
        }

        /// Called once the canvas has loaded its page drawing: everything in
        /// it is old ink, not a fresh gesture.
        func primeStrokeCounts() {
            guard let canvas else { return }
            previousStrokeCount = canvas.drawing.strokes.count
            settledStrokeCount = previousStrokeCount
        }

        // MARK: Tick / cross gesture watch

        private func watchForMarkGestures(in canvasView: PKCanvasView) {
            let strokes = canvasView.drawing.strokes
            let count = strokes.count
            defer { previousStrokeCount = count }

            if count > previousStrokeCount {
                let newStrokes = strokes.suffix(count - previousStrokeCount)
                for stroke in newStrokes {
                    let points = stroke.path.interpolatedPoints(by: .distance(4)).map(\.location)
                    guard points.count > 4 else { continue }
                    // A single tick is a complete mark on its own. Settling it
                    // immediately means three quick ticks count as three
                    // marks instead of being swallowed by a batched gesture.
                    if MarkGestureClassifier.classify(strokes: [points]) == .tick {
                        pendingStrokes.removeAll()
                        gestureWorkItem?.cancel()
                        numberStrokes.removeAll()
                        numberWorkItem?.cancel()
                        settle(.tick, strokes: [points], in: canvasView)
                    } else {
                        pendingStrokes.append(points)
                        numberStrokes.append(points)
                    }
                }
                if !pendingStrokes.isEmpty {
                    scheduleGestureEvaluation()
                }
                if !numberStrokes.isEmpty {
                    scheduleNumberEvaluation()
                }
            } else if count < previousStrokeCount {
                // Erasing resets the pending gesture and any half-written number.
                pendingStrokes.removeAll()
                gestureWorkItem?.cancel()
                numberStrokes.removeAll()
                numberWorkItem?.cancel()
                settledStrokeCount = count
            } else if count > 0 {
                // Same stroke count: the newest stroke may have grown — a
                // quick second touch that lands where the last one lifted
                // continues the same stroke (PencilKit merges them). Re-sample
                // so the gesture is judged on its final shape — unless that
                // stroke already settled a tick.
                guard count > settledStrokeCount, let last = strokes.last else { return }
                let points = last.path.interpolatedPoints(by: .distance(4)).map(\.location)
                if points.count > 4 {
                    if !pendingStrokes.isEmpty {
                        pendingStrokes[pendingStrokes.count - 1] = points
                    } else {
                        pendingStrokes.append(points)
                    }
                    if !numberStrokes.isEmpty {
                        numberStrokes[numberStrokes.count - 1] = points
                    } else {
                        numberStrokes.append(points)
                    }
                    scheduleGestureEvaluation()
                    scheduleNumberEvaluation()
                }
            }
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
            settledStrokeCount = canvas.drawing.strokes.count
            onMarkGesture(verdict, normalized, bounds)
        }

        private func scheduleGestureEvaluation() {
            gestureWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let strokes = pendingStrokes
                guard !strokes.isEmpty, let canvas else { return }
                let verdict = MarkGestureClassifier.classify(strokes: strokes)
                NSLog("MARK-GESTURE strokes=%d verdict=%@", strokes.count, String(describing: verdict))
                if verdict == .none {
                    // No decision yet — keep the newest stroke so the next
                    // stroke can chain into a two-stroke mark.
                    pendingStrokes = [strokes.last!]
                    return
                }
                pendingStrokes.removeAll()
                // A settled tick/cross is not the start of a number — stop
                // the written-mark path from reading it.
                numberStrokes.removeAll()
                numberWorkItem?.cancel()
                settle(verdict, strokes: strokes, in: canvas)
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
        private func scheduleNumberEvaluation() {
            numberWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let canvas else { return }
                let strokes = numberStrokes
                guard !strokes.isEmpty else { return }
                let bounds = canvas.bounds.size
                let center = MarkGestureClassifier.center(of: strokes)
                let normalized = CGPoint(
                    x: min(max(center.x / max(bounds.width, 1), 0), 1),
                    y: min(max(center.y / max(bounds.height, 1), 0), 1)
                )
                // Outside every box: drop the buffer without spending a
                // recognition pass. The ink itself stays on the page.
                guard scoreBoxes.contains(where: { $0.contains(normalized) }) else {
                    numberStrokes.removeAll()
                    return
                }
                Task { [weak self] in
                    guard let candidate = await WrittenMarkRecognizer.recognize(strokes) else { return }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        // More ink arrived while recognizing — a longer
                        // number is being written; the next quiet period
                        // re-reads it whole.
                        guard self.numberStrokes.count == strokes.count else { return }
                        self.numberStrokes.removeAll()
                        self.settledStrokeCount = canvas.drawing.strokes.count
                        NSLog("MARK-WRITTEN value=%.0f", candidate.mark)
                        self.onWrittenMark(candidate.mark, normalized, bounds)
                    }
                }
            }
            numberWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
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
final class CanvasWindowView: UIView {
    let canvas = PKCanvasView()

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

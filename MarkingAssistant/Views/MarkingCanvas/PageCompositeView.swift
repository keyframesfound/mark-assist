import PDFKit
import PencilKit
import SwiftUI

/// One page on the review canvas. Its marks and highlights belong to the
/// student that page came from — in question-by-question mode the stack holds
/// pages from several students, so results can't be filtered by page index
/// alone.
struct ReviewPage: Identifiable {
    let page: SubmissionPage
    let results: [QuestionResult]
    let bookmarks: [BookmarkRect]
    /// Shown as a pill on the page in question-by-question mode.
    var studentLabel: String?
    /// The mark a sidebar jump just landed on, plus a counter that re-fires
    /// the flash when the same mark is chosen twice.
    var flashMarkID: UUID?
    var flashToken: Int = 0
    var id: UUID { page.id }
}

/// One page: base JPEG + PencilKit canvas + AI suggestion badges + review
/// bookmark rectangles. Bookmark create/delete arrive as callbacks — this
/// view is hosted inside a UIHostingController that does NOT inherit the
/// SwiftUI environment, so a `@Environment(\.modelContext)` here would not
/// be the app's real context.
struct PageCompositeView: View {
    let page: SubmissionPage
    @ObservedObject var controller: CanvasToolController
    let bookmarkMode: Bool
    /// The marks and highlights that belong to THIS page's student.
    let pageResults: [QuestionResult]
    let pageBookmarks: [BookmarkRect]
    /// OCR lines for this page; they pick the margin with room.
    @State private var pageBlocks: [OCRTextBlock] = []
    /// The page's score-box fields all share one writing session, so moving
    /// between boxes hands the Pencil over inside this page — never to a field
    /// on another student's paper.
    @State private var scribbleSession = ScribbleSession()
    /// The page bitmap, decoded off the main thread and swapped in when ready.
    @State private var pageImage: UIImage?
    /// A mark to flash after a sidebar jump.
    var flashMarkID: UUID?
    var flashToken: Int = 0
    /// Fires after a decision or fresh ink — carries the submission that owns
    /// the page (question mode shows several students at once).
    let onStateChange: (Submission) -> Void
    /// Fresh ink only. Kept apart from `onStateChange` because every stroke
    /// no longer has to re-check the whole submission's status; the paper just
    /// gets saved and re-exported on its own, slower clock.
    var onInkChanged: (Submission) -> Void = { _ in }
    /// A score box was tapped — open this mark's reasoning in the sidebar.
    var onShowReasoning: (QuestionResult) -> Void = { _ in }
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onMoveBookmark: (BookmarkRect) -> Void = { _ in }
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            // Computed once per pass. `scoreBoxes` re-derives the margin and
            // re-places every box, and it used to run on each of the dozen
            // accesses below; the per-box result lookups used to be linear
            // scans of `pageResults`. Same boxes, same first-match semantics.
            let boxes = scoreBoxes(onScreenHeight: height)
            let marginForPage = margin
            let resultsByRef = Dictionary(
                pageResults.map { ($0.questionRef, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            ZStack(alignment: .topLeading) {
                if let pageImage {
                    Image(uiImage: pageImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    // Same layout box as the image: the outer `.aspectRatio`
                    // already fixes the page's shape.
                    Rectangle().fill(MAColor.surfaceContainer)
                }

                // The score boxes sit on the paper, under the ink: they read
                // as part of the sheet, and a score written over one is still
                // the topmost thing on the page.
                ForEach(boxes.indices, id: \.self) { index in
                    let box = boxes[index]
                    let result = resultsByRef[box.questionRef]
                    ScoreBoxGuide(
                        box: box,
                        maxMark: maxMark(for: box.questionRef, in: resultsByRef),
                        pageWidth: width,
                        pageHeight: height,
                        conflictMark: result?.aiMarkConflict,
                        isActive: !controller.isPanMode && !controller.isBookmarkToolActive,
                        isWritten: result?.markedByNumber == true
                    )
                }

                // The live canvas is always mounted, in every mode. Swapping to
                // a rendered preview in scroll mode made the teacher's ink
                // look washed out the moment they put the pen down.
                do {
                    CanvasPageView(
                        page: page,
                        controller: controller,
                        onDrawingChanged: { data in
                            page.pkDrawingData = data
                            // Fresh ink belongs to the exported paper, so let
                            // the workspace persist it and refresh the Drive copy.
                            notifyInkChange()
                        },
                        // Ticks and crosses are drafting: ink on the page,
                        // never a mark.
                        onMarkGesture: { _, _, _ in },
                        onWrittenMark: { value, normalized, _ in
                            // The box holding the ink owns the score; only ink
                            // written away from every box falls back to the
                            // nearest row.
                            let ref = boxes.first {
                                $0.rect.contains(normalized)
                            }?.questionRef
                                ?? MarkTargeting.target(atY: normalized.y, results: pageResults)?
                                    .questionRef
                            guard let ref else { return }
                            applyWrittenMark(value, to: ref)
                        },
                        onTickInkChanged: { _, emptiedBoxes in
                            repairWrittenScores(emptiedBoxes: emptiedBoxes)
                        },
                        scoreBoxes: boxes
                    )
                    // The canvas lives in the page image's own coordinate space
                    // (1 pt = 1 px), so strokes mean the same thing on the paper,
                    // in the feed's crops, and in the exported PDF. SwiftUI scales
                    // it down to the on-screen page. The trailing frame pins the
                    // scaled drawing to the page's layout box: without it the
                    // page-sized canvas reports page-sized layout, which enlarges
                    // the stack's coordinate space and drifts every annotation —
                    // badges, score boxes, ink — away from the paper below.
                    .frame(width: page.width, height: page.height)
                    .scaleEffect(width / max(page.width, 1), anchor: .topLeading)
                    .frame(width: width, height: height, alignment: .topLeading)
                    .allowsHitTesting(!bookmarkMode)
                }

                // A tap target for when the Scribble field is not mounted.
                // It sits under the field, so handwriting still reaches the
                // field when it exists.
                if showsScoreBoxTaps {
                    ForEach(boxes.indices, id: \.self) { index in
                        let box = boxes[index]
                        if let owner = resultsByRef[box.questionRef] {
                            ScoreBoxTapTarget(
                                box: box,
                                pageWidth: width,
                                pageHeight: height,
                                onTap: { onShowReasoning(owner) }
                            )
                        }
                    }
                }

                // The system handwriting recogniser is attached to the box
                // itself: write the score there and it is read as text the
                // instant the pen lifts. Ink anywhere else stays ink and goes
                // to the stroke reader, which is the fallback.
                if scribbleFieldsMounted {
                    ForEach(boxes.indices, id: \.self) { index in
                        let box = boxes[index]
                        if let owner = resultsByRef[box.questionRef] {
                            ScoreScribbleBox(
                                box: box,
                                session: scribbleSession,
                                maxMark: owner.maxMark,
                                pageWidth: width,
                                pageHeight: height,
                                onScore: { value in
                                    applyWrittenMark(value, to: box.questionRef)
                                },
                                onTap: { onShowReasoning(owner) }
                            )
                        }
                    }
                }

                // One tap takes the AI's number as the teacher's own. It is a
                // finger target placed clear of the box, and it disappears the
                // moment a number is written — the box is the source of truth,
                // not a decision.
                if scoreBoxesInteractive {
                    ForEach(boxes.indices, id: \.self) { index in
                        let box = boxes[index]
                        if let owner = resultsByRef[box.questionRef], !owner.markedByNumber {
                            ScoreTickButton(
                                box: box,
                                pageWidth: width,
                                pageHeight: height,
                                placement: ScoreTickButton.placement(
                                    for: box,
                                    among: boxes,
                                    pageWidth: width,
                                    pageHeight: height
                                ),
                                onTap: {
                                    applyWrittenMark(owner.aiMark, to: box.questionRef)
                                }
                            )
                        }
                    }
                }

                ForEach(pageResults, id: \.id) { result in
                    // The mark sits in the margin beside its own score box —
                    // the same rule the feed uses. Parked at the answer's end
                    // it landed on the last printed words and on the box.
                    AISuggestionBadgeView(
                        result: result,
                        pageWidth: width,
                        pageHeight: height,
                        compact: true,
                        margin: marginForPage,
                        scoreBoxRect: boxes
                            .first { $0.questionRef == result.questionRef }?
                            .rect,
                    )
                    // Ghost ink, not a control: the badge sits exactly over
                    // the score box, and taking hits meant the box underneath
                    // never saw a tap — the reasoning would not open on a
                    // question whose AI mark was still undecided, and the tick
                    // bar beside it could lose the same touch.
                    .allowsHitTesting(false)
                }

                // Capture sits UNDER the existing highlights: a Pencil drag
                // that starts on one moves it, and a drag on empty paper draws
                // a new one. Only the Pencil is eligible, so fingers still pan.
                if bookmarkMode {
                    bookmarkCaptureLayer(width: width, height: height)
                }

                // The total on the paper itself, in the same rect the
                // exported PDF uses: the paper's own marks field when it
                // prints one, the top-right whitespace otherwise.
                if page.pageIndex == 0,
                   let submission = page.submission,
                   submission.results.contains(where: { $0.hasDecidedMark }) {
                    PaperTotalLabel(
                        total: submission.liveTotal,
                        maxTotal: submission.assignment?.maxTotal ?? 0,
                        field: submission.assignment?.totalFieldRect,
                        pageWidth: width,
                        pageHeight: height
                    )
                    .allowsHitTesting(false)
                }

                ForEach(pageBookmarks, id: \.id) { bookmark in
                    BookmarkOverlayView(
                        bookmark: bookmark,
                        pageWidth: width,
                        pageHeight: height,
                        onDelete: { deleteBookmark(bookmark) },
                        onEditNote: { onEditNoteBookmark(bookmark) },
                        onCommit: { onMoveBookmark(bookmark) }
                    )
                    // The highlight tool is one mode now: a Pencil stroke
                    // creates a highlight, a Pencil drag on an existing one
                    // moves it, a finger only navigates.
                    .allowsHitTesting(bookmarkMode)
                }

                if let flashMarkID,
                   let target = pageResults.first(where: { $0.id == flashMarkID }) {
                    MarkFlashRing(token: flashToken, diameter: 96)
                        .position(
                            x: CGFloat(target.anchorX) * width,
                            y: CGFloat(target.anchorY) * height
                        )
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .task(id: page.imageRelativePath) {
                pageImage = await PDFProcessingService.shared.pageImage(
                    relativePath: page.imageRelativePath,
                    maxPixelSize: PDFProcessingService.storedLongEdge
                )
            }
        }
        .aspectRatio(page.width / max(page.height, 1), contentMode: .fit)
        .background(MAColor.surfaceLowest)
        .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.outlineVariant.opacity(0.35), lineWidth: 0.5)
        }
        .shadow(color: MAShadow.tint.opacity(0.08), radius: 8, x: 0, y: 3)
    }

    private func notifyStateChange() {
        guard let submission = page.submission else { return }
        onStateChange(submission)
    }

    private func notifyInkChange() {
        guard let submission = page.submission else { return }
        onInkChanged(submission)
    }

    /// True while score boxes are live controls rather than page ink.
    ///
    /// Pan mode no longer switches them off: a Pencil inside a score box is
    /// always a score, and fingers still pan because the paper's scroll view
    /// ignores Pencil touches outright.
    private var scoreBoxesInteractive: Bool {
        !controller.isBookmarkToolActive && controller.selectedTool != .eraser
    }

    /// Read the revision so a Scribble-availability flip re-renders this page;
    /// the answer itself is read live and never stored.
    private var scribbleAvailableNow: Bool {
        _ = ScribbleSupport.shared.revision
        return ScribbleSupport.isAvailable
    }

    /// Whether the boxes currently carry a writing field.
    private var scribbleFieldsMounted: Bool {
        scoreBoxesInteractive && scribbleAvailableNow
    }

    /// A tap target is only needed when no field is there to take the tap.
    ///
    /// It used to also mount whenever Scribble was unavailable, on the theory
    /// that no field would be there to take the tap. That made the box dead on
    /// a device without Scribble: with a pen in hand there is no field *and*
    /// no canvas under the target, so every pencil stroke was swallowed by the
    /// tap gesture — no ink, and a tap opened the reasoning drawer instead.
    /// With a pen in hand the box belongs to the ink, whether that ink is read
    /// by Scribble or by the stroke reader.
    private var showsScoreBoxTaps: Bool {
        guard controller.selectedTool != .eraser else { return false }
        return !scribbleFieldsMounted
    }

    // MARK: Score boxes

    /// Right margin when the page's printed lines leave room there, left
    /// otherwise.
    private var margin: ScoreBox.Margin {
        ScoreBox.preferredMargin(
            blocks: pageBlocks,
            pageAspect: page.height / max(page.width, 1)
        )
    }

    /// One square box per mark, in the page's chosen margin. They are
    /// allocated together so neighbouring boxes never overlap, and sit as
    /// close to their own answer as that allows. These mirror what the feed
    /// draws: ink written in one settles that question, ink anywhere else
    /// does not.
    private func scoreBoxes(onScreenHeight height: CGFloat) -> [ScoreBox] {
        let size = ScoreBox.sizeForMargin(
            blocks: pageBlocks,
            margin: margin,
            pageAspect: page.height / max(page.width, 1)
        )
        return ScoreBox.placements(
            for: pageResults.map { ($0.questionRef, $0.anchorY) },
            margin: margin,
            size: size,
            // Leave room under every box for its tick. The gap is a page
            // fraction, so the reserved space is the control's height taken
            // at the size the page is actually drawn.
            minimumGap: ScoreTickButton.reservedHeight / max(height, 1),
            bottomReserve: ScoreTickButton.reservedHeight / max(height, 1)
        )
    }

    private func maxMark(for questionRef: String, in results: [String: QuestionResult]) -> Double {
        results[questionRef]?.maxMark ?? 0
    }

    // MARK: Bookmarks

    /// In bookmark mode the whole page is a capture surface: drag out a
    /// rectangle and it becomes a persisted review bookmark on release.
    private func bookmarkCaptureLayer(width: CGFloat, height: CGFloat) -> some View {
        return CaptureLayer(
            pageWidth: width,
            pageHeight: height,
            onCreate: { normalizedRect in
                guard let submission = page.submission else { return }
                onCreateBookmark(submission, page.pageIndex, normalizedRect)
            }
        )
    }

    /// Keep the handwriting that Scribble read: it belongs on the paper, in the
    /// export, and under the teacher's eye.
    private func commitScribbleInk(_ lines: [[CGPoint]], box: ScoreBox) {
        // Snapshot on the main actor, append off it: decoding and re-encoding
        // the page's whole drawing is the heaviest thing in this path, and it
        // used to run inside the pen-lift callback — where it ate the next
        // box's first strokes.
        let existing = page.pkDrawingData
        let pageWidth = page.width
        let pageHeight = page.height
        let pageID = page.id
        let ink = inkForScribble
        Task.detached(priority: .userInitiated) {
            guard let data = ScoreInk.append(
                lines,
                to: existing,
                pageWidth: pageWidth,
                pageHeight: pageHeight,
                ink: ink,
                replacing: box.rect
            ) else { return }
            await MainActor.run {
                self.page.pkDrawingData = data
                notifyInkChange()
                NotificationCenter.default.post(
                    name: .pageInkChanged,
                    object: pageID,
                    userInfo: ["data": data, "source": UUID()]
                )
            }
        }
    }

    /// The ink the teacher is actually holding: its saved colour and nib, not
    /// the tool's factory default.
    private var inkForScribble: PKInk {
        controller.style(for: controller.selectedTool).pkInk
    }

    private func deleteBookmark(_ bookmark: BookmarkRect) {
        onDeleteBookmark(bookmark)
    }

    /// The teacher wrote a number beside a question's answer — Vision read it;
    /// that question takes the value outright. Unlike a tick, a written number
    /// may rewrite a mark the teacher already accepted: correcting "2" to "3"
    /// is the same gesture as writing it the first time.
    private func applyWrittenMark(_ value: Double, to ref: String) {
        // The box that was written in names the question. Ink written away
        // from every box is resolved to the nearest row before this point.
        guard let target = pageResults.first(where: { $0.questionRef == ref }) else { return }
        guard MarkSettlement.applyWritten(value, to: target) != .ignored else { return }
        MAHaptic.fire(.success)
        MarkingLog.debug("MARK-APPLY-WRITTEN ref=\(target.questionRef) value=\(value)")
        notifyStateChange()
    }

    /// A written score whose ink was erased is gone with it. Ticks and
    /// crosses are drafting, so erasing one changes nothing.
    private func repairWrittenScores(emptiedBoxes: Set<String>) {
        var changed = false
        for result in pageResults
        where result.markedByNumber && emptiedBoxes.contains(result.questionRef) {
            result.finalMark = 0
            result.state = .rejected
            result.markedByNumber = false
            result.markedByHand = true
            changed = true
        }
        if changed { notifyStateChange() }
    }

    /// Which question owns ink at this point. Marks split the page into
    /// contiguous vertical bands at the midpoints between neighbours, so a
    /// tick or score anywhere inside a question's own row attaches to it —
    /// far more forgiving than the small radius this used to use. Nothing is
    /// closed to ink: an AI mark the teacher already approved or rejected can
    /// still be ticked, crossed or corrected by hand.
    private func gestureTarget(at normalized: CGPoint) -> QuestionResult? {
        MarkTargeting.target(atY: normalized.y, results: pageResults)
    }
}

/// The continuous vertical page stack now lives inside `PageZoomScroller`
/// (PageZoomScroller.swift), a native UIScrollView that zooms, pans and
/// scrolls the pages GoodNotes-style.

/// Bookmark-tool capture surface: tracks the drag to draw a draft rectangle,
/// then persists it as a `BookmarkRect` on release.
///
/// The drag is a Pencil-only UIKit recogniser, not a SwiftUI `DragGesture`:
/// a finger drags the page, and only the Pencil draws highlights.
private struct CaptureLayer: View {
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onCreate: (CGRect) -> Void

    var body: some View {
        BookmarkCaptureSurface { rect in
            onCreate(CGRect(
                x: max(rect.minX / max(pageWidth, 1), 0),
                y: max(rect.minY / max(pageHeight, 1), 0),
                width: min(rect.width / max(pageWidth, 1), 1),
                height: min(rect.height / max(pageHeight, 1), 1)
            ))
        }
    }
}


/// The paper's total, drawn where the paper prints its own field — and in the
/// top-right whitespace when it does not. The rect comes from `PaperTotal`, the
/// same resolver the PDF export uses, so the screen and the paper agree.
private struct PaperTotalLabel: View {
    let total: Double
    let maxTotal: Double
    let field: CGRect?
    let pageWidth: CGFloat
    let pageHeight: CGFloat

    private var string: String {
        PaperTotal.text(total: total, maxTotal: maxTotal, field: field)
    }

    private var fontSize: CGFloat {
        guard let field else { return pageHeight * 0.020 }
        return max(field.height * pageHeight * 0.70, 9)
    }

    var body: some View {
        let size = Self.size(of: string, fontSize: fontSize)
        let rect = PaperTotal.rect(
            field: field,
            pageSize: CGSize(width: pageWidth, height: pageHeight),
            textSize: size
        )
        Text(string)
            .font(.system(size: fontSize, weight: .bold).monospacedDigit())
            .foregroundStyle(MAInk.pen)
            .position(x: rect.midX, y: rect.midY)
    }

    /// Measured with the same face the PDF uses, so the centred text lands in
    /// the middle of the printed blank rather than near it.
    private static func size(of string: String, fontSize: CGFloat) -> CGSize {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        return (string as NSString).size(withAttributes: [.font: font])
    }
}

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
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onMoveBookmark: (BookmarkRect) -> Void = { _ in }
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            ZStack(alignment: .topLeading) {
                if let image = PDFProcessingService.shared.loadPageImage(relativePath: page.imageRelativePath) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(MAColor.surfaceContainer)
                }

                // The score boxes sit on the paper, under the ink: they read
                // as part of the sheet, and a score written over one is still
                // the topmost thing on the page.
                ForEach(scoreBoxes.indices, id: \.self) { index in
                    let box = scoreBoxes[index]
                    ScoreBoxGuide(
                        box: box,
                        maxMark: maxMark(for: box.questionRef),
                        pageWidth: width,
                        pageHeight: height,
                        ghostMark: pageResults
                            .first { $0.questionRef == box.questionRef }
                            .flatMap { $0.state == .suggested ? $0.aiMark : nil },
                        conflictMark: pageResults
                            .first { $0.questionRef == box.questionRef }?
                            .aiMarkConflict,
                        isActive: !controller.isPanMode && !controller.isBookmarkToolActive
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
                        onMarkGesture: { verdict, normalized, _ in
                            applyMarkGesture(verdict, at: normalized)
                        },
                        onWrittenMark: { value, normalized, _ in
                            applyWrittenMark(value, at: normalized)
                        },
                        onTickInkChanged: { centres, emptiedBoxes in
                            repairTickMarks(centres, emptiedBoxes: emptiedBoxes)
                        },
                        scoreBoxes: scoreBoxes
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

                // The system handwriting recogniser is attached to the box
                // itself: write the score there and it is read as text the
                // instant the pen lifts. Ink anywhere else stays ink and goes
                // to the stroke reader, which is the fallback.
                if !controller.isPanMode,
                   !controller.isBookmarkToolActive,
                   controller.selectedTool != .eraser {
                    ForEach(scoreBoxes.indices, id: \.self) { index in
                        let box = scoreBoxes[index]
                        ScoreScribbleBox(
                            box: box,
                            maxMark: maxMark(for: box.questionRef),
                            pageWidth: width,
                            pageHeight: height,
                            onScore: { value in
                                applyWrittenMark(
                                    value,
                                    at: CGPoint(x: box.rect.midX, y: box.rect.midY)
                                )
                            },
                            onStroke: { lines in
                                commitScribbleInk(lines, box: box)
                            }
                        )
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
                        onStateChange: notifyStateChange,
                        compact: true,
                        margin: margin,
                        scoreBoxRect: scoreBoxes
                            .first { $0.questionRef == result.questionRef }?
                            .rect,
                        otherScoreBoxes: scoreBoxes
                            .filter { $0.questionRef != result.questionRef }
                            .map(\.rect)
                    )
                    .allowsHitTesting(!bookmarkMode)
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
                    // Highlights are part of the page until the teacher opens
                    // the highlight tool in Edit — otherwise a pen stroke that
                    // crosses one would drag it away instead of marking.
                    .allowsHitTesting(bookmarkEditing)
                }

                if let flashMarkID,
                   let target = pageResults.first(where: { $0.id == flashMarkID }) {
                    MarkFlashRing(token: flashToken, diameter: 96)
                        .position(
                            x: CGFloat(target.anchorX) * width,
                            y: CGFloat(target.anchorY) * height
                        )
                }

                if bookmarkMode, controller.bookmarkSubmode == .add {
                    bookmarkCaptureLayer(width: width, height: height)
                }
            }
            .frame(width: width, height: height)
            .clipped()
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

    /// Highlights accept touches only while the highlight tool is in Edit.
    private var bookmarkEditing: Bool {
        bookmarkMode && controller.isBookmarkEditing
    }

    // MARK: Score boxes

    /// Right margin when the page's printed lines leave room there, left
    /// otherwise.
    private var margin: ScoreBox.Margin {
        ScoreBox.preferredMargin(blocks: pageBlocks)
    }

    /// One red box per mark, in the page's chosen margin. They are allocated
    /// together so neighbouring boxes never overlap, and sit as close to
    /// their own answer as that allows. These mirror what the feed draws: ink
    /// written in one settles that question, ink anywhere else does not.
    private var scoreBoxes: [ScoreBox] {
        ScoreBox.placements(
            for: pageResults.map { ($0.questionRef, $0.anchorY) },
            margin: margin
        )
    }

    private func maxMark(for questionRef: String) -> Double {
        pageResults.first { $0.questionRef == questionRef }?.maxMark ?? 0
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
        guard let data = ScoreInk.append(
            lines,
            to: page,
            ink: inkForScribble,
            replacing: box.rect
        ) else { return }
        notifyInkChange()
        NotificationCenter.default.post(
            name: .pageInkChanged,
            object: page.id,
            userInfo: ["data": data, "source": UUID()]
        )
    }

    /// The ink the teacher is actually holding: its saved colour and nib, not
    /// the tool's factory default.
    private var inkForScribble: PKInk {
        controller.style(for: controller.selectedTool).pkInk
    }

    private func deleteBookmark(_ bookmark: BookmarkRect) {
        onDeleteBookmark(bookmark)
    }

    /// The teacher drew a tick or cross on the paper. `MarkSettlement` owns
    /// what each glyph means, so the feed and the paper can't disagree.
    private func applyMarkGesture(
        _ verdict: MarkGestureClassifier.Verdict,
        at normalized: CGPoint
    ) {
        guard verdict != .none,
              let target = gestureTarget(at: normalized) else { return }

        switch verdict {
        case .tick:
            guard MarkSettlement.applyTick(to: target) != .ignored else { return }
            MAHaptic.fire(.success)
        case .cross:
            MarkSettlement.applyCross(to: target)
            MAHaptic.fire(.warning)
        case .none:
            return
        }
        notifyStateChange()
    }

    /// The teacher wrote a number beside a question's answer — Vision read it;
    /// that question takes the value outright. Unlike a tick, a written number
    /// may rewrite a mark the teacher already accepted: correcting "2" to "3"
    /// is the same gesture as writing it the first time.
    private func applyWrittenMark(
        _ value: Double,
        at normalized: CGPoint
    ) {
        // The score belongs to the question whose row it was written in — the
        // same band rule ticks use. The red box makes that row obvious; a
        // number written under the answer counts just the same.
        guard let target = gestureTarget(at: normalized) else { return }
        guard MarkSettlement.applyWritten(value, to: target) != .ignored else { return }
        MAHaptic.fire(.success)
        NSLog("MARK-APPLY-WRITTEN ref=%@ value=%.0f", target.questionRef, value)
        notifyStateChange()
    }

    /// After ink is erased, the ticks left on the page are the score. A
    /// question the teacher marked with ticks loses a mark when a tick is
    /// deleted, and goes back to zero when none are left.
    private func repairTickMarks(_ centres: [CGPoint], emptiedBoxes: Set<String>) {
        var counts: [String: Int] = [:]
        for centre in centres {
            guard let target = MarkTargeting.target(atY: centre.y, results: pageResults)
            else { continue }
            counts[target.questionRef, default: 0] += 1
        }

        var changed = false
        for result in pageResults {
            // A written score whose ink was erased is gone with it.
            if result.markedByNumber, emptiedBoxes.contains(result.questionRef) {
                result.finalMark = 0
                result.state = .rejected
                result.markedByNumber = false
                result.markedByHand = true
                changed = true
                continue
            }
            guard result.markedByHand, !result.markedByNumber else { continue }
            let count = min(counts[result.questionRef] ?? 0, Int(result.maxMark))
            guard result.finalMark != Double(count) else { continue }
            result.finalMark = Double(count)
            result.state = count > 0 ? .confirmed : .rejected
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
private struct CaptureLayer: View {
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onCreate: (CGRect) -> Void

    @State private var draft: CGRect?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                if let draft {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MABookmark.fill)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MABookmark.ink, style: StrokeStyle(lineWidth: 1.6, dash: [6, 4]))
                        }
                        .frame(width: draft.width * pageWidth, height: draft.height * pageHeight)
                        .position(
                            x: (draft.midX) * pageWidth,
                            y: (draft.midY) * pageHeight
                        )
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = value.startLocation
                        let current = value.location
                        let rect = CGRect(
                            x: min(start.x, current.x),
                            y: min(start.y, current.y),
                            width: abs(current.x - start.x),
                            height: abs(current.y - start.y)
                        )
                        draft = CGRect(
                            x: max(rect.origin.x / max(pageWidth, 1), 0),
                            y: max(rect.origin.y / max(pageHeight, 1), 0),
                            width: min(rect.width / max(pageWidth, 1), 1),
                            height: min(rect.height / max(pageHeight, 1), 1)
                        )
                    }
                    .onEnded { _ in
                        if let draft, draft.width * pageWidth > 24, draft.height * pageHeight > 24 {
                            onCreate(draft)
                        }
                        self.draft = nil
                    }
            )
    }
}

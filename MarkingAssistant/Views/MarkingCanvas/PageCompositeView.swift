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
    var scoreBoxCustomization = ScoreBoxCustomization()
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
    /// Downsampled ink map of the same bitmap. The note placement reads it to
    /// tell white space from handwriting; nil until the page decodes, which
    /// only means the first layout uses the rectangle fallback.
    @State private var inkMap: PageInkMap?
    /// The vision pass's answer areas for this page, keyed by question ref.
    /// Empty until detection lands — and empty for good on a paper the pass
    /// could not read, which simply leaves the margin boxes on their own.
    @State private var pageRegions: [String: QuestionRegion] = [:]
    /// The page `pageRegions` belongs to. The page stack recycles its hosted
    /// views, so a new page must drop the last one's boxes rather than draw
    /// them over someone else's answers.
    @State private var regionsPageID: UUID?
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
    /// The paper's display switches. Passed in, not read from the model: this
    /// view is hosted by a UIKit scroll view, so a change here is what makes
    /// the overlay redraw.
    var showsComments: Bool = true
    var showsAnswerAreas: Bool = true
    var scoreBoxCustomization = ScoreBoxCustomization()
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onMoveBookmark: (BookmarkRect) -> Void = { _ in }
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }

    var body: some View {
        // These overlays use page fractions. Rotation only changes how those
        // fractions map to the screen, so keep their layout outside the size reader.
        let displayImage = pageImage ?? PDFProcessingService.shared.cachedPageImage(relativePath: page.imageRelativePath)
        let results = visibleResults
        let pageAspect = page.height / max(page.width, 1)
        let layout = ScoreBoxColumn.layout(
            results: results,
            blocks: pageBlocks,
            pageAspect: pageAspect,
            multipleChoiceRefs: MultipleChoiceMarker.multipleChoiceRefs(
                in: page.submission?.assignment?.questionSpecs ?? []
            ),
            customization: scoreBoxCustomization
        )
        let mergedGroups = layout.groups
        let mergedRefs = Set(mergedGroups.flatMap(\.refs))
        let boxes = layout.boxes
        let groupsByKey = Dictionary(
            mergedGroups.map { ($0.positionKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // Every box the teacher can see is a place they can write. A merged run
        // shares one box, so that box is the settlement target and its number
        // is read as the run's total (see applyWrittenRun); excluding it left
        // the box unable to take a hand-written mark at all.
        let settlementBoxes = boxes
        let marginForPage = margin
        let resolvedRegions = showsAnswerAreas || showsComments
            ? AnswerRegionRefiner.resolve(
                detected: pageRegions,
                fallbacks: AnswerRegionFallback.regions(for: results),
                ocrBlocks: pageBlocks
            )
            : [:]
        let labels = showsComments ? MarkLabelLayout.feedbackPlacements(
            results: results, regions: resolvedRegions, detected: pageRegions,
            scoreBoxes: boxes, ocrBlocks: pageBlocks, ink: inkMap, pageAspect: pageAspect
        ) : [:]
        let resultsByRef = Dictionary(results.map { ($0.questionRef, $0) }, uniquingKeysWith: { first, _ in first })
        let boxRects = Dictionary(boxes.map { ($0.questionRef, $0.rect) }, uniquingKeysWith: { first, _ in first })
        let marks = showsAnswerAreas ? AnswerRegionOverlay.marks(
            results: results,
            regions: resolvedRegions,
            marginLeft: 1 - ScoreBox.leadingInset - ScoreBox.sizeForMargin(
                blocks: pageBlocks, margin: .right, pageAspect: pageAspect
            ).width
        ) : []
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let tickPlacements = scoreTickPlacements(
                boxes: boxes, groups: mergedGroups, resultsByRef: resultsByRef, width: width, height: height
            )
            ZStack(alignment: .topLeading) {
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    // Same layout box as the image: the outer `.aspectRatio`
                    // already fixes the page's shape.
                    Rectangle().fill(MAColor.surfaceContainer)
                }

                // The answer areas sit under their own score boxes and tick
                // buttons: the outline is a wash on the paper, and the box's
                // number, tick and tap target must stay on top of it.
                if !marks.isEmpty {
                    AnswerRegionOverlay(marks: marks, pageWidth: width, pageHeight: height)
                }

                mergedGuideLayer(
                    groups: mergedGroups, boxes: boxes, placements: tickPlacements, width: width, height: height
                )

                // The score boxes sit on the paper, under the ink: they read
                // as part of the sheet, and a score written over one is still
                // the topmost thing on the page.
                scoreGuideLayer(
                    boxes: boxes,
                    resultsByRef: resultsByRef,
                    width: width,
                    height: height
                )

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
                        onWrittenMark: { ref, value in
                            if let group = groupsByKey[ref] {
                                applyWrittenMark(value, to: group)
                            } else {
                                applyWrittenMark(value, to: ref)
                            }
                        },
                        onTickInkChanged: scoreBoxCustomization.hasLayoutEdits ? nil : { _, emptied in
                            repairWrittenScores(emptiedBoxes: emptied)
                        },
                        scoreBoxes: settlementBoxes,
                        onFingerTap: { normalized in
                            // A finger on the paper: a tap in a score box asks
                            // for that question's reasoning. The canvas is the
                            // page's topmost view, so this always arrives.
                            guard !bookmarkMode,
                                  let box = settlementBoxes.first(where: { $0.rect.contains(normalized) })
                            else { return }
                            let owner = groupsByKey[box.questionRef].map { group in
                                // A merged run opens the first question still
                                // waiting on the teacher, so the tap lands on
                                // something that needs deciding.
                                group.refs.compactMap { resultsByRef[$0] }
                                    .first { $0.state == .suggested }
                                    ?? group.refs.compactMap { resultsByRef[$0] }.first
                            } ?? resultsByRef[box.questionRef]
                            guard let owner else { return }
                            onShowReasoning(owner)
                        },
                        // The whole-paper screen is where the Pencil's
                        // double-tap flips to the eraser; a crop must not.
                        pencilDoubleTapEnabled: true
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
                if scribbleFieldsMounted {
                    ForEach(boxes.indices, id: \.self) { index in
                        let box = boxes[index]
                        if let group = groupsByKey[box.questionRef] {
                            // A merged run takes one number for the whole run,
                            // so its field accepts up to the run's total.
                            ScoreScribbleBox(
                                box: box,
                                session: scribbleSession,
                                maxMark: group.total,
                                pageWidth: width,
                                pageHeight: height,
                                onScore: { value in
                                    applyWrittenMark(value, to: group)
                                }
                            )
                        } else if let owner = resultsByRef[box.questionRef] {
                            ScoreScribbleBox(
                                box: box,
                                session: scribbleSession,
                                maxMark: owner.maxMark,
                                pageWidth: width,
                                pageHeight: height,
                                onScore: { value in
                                    applyWrittenMark(value, to: box.questionRef)
                                }
                            )
                        }
                    }
                }

                // One tap takes the AI's number as the teacher's own. A
                // finger or the Pencil can press it, and it disappears the
                // moment a number is written — the box is the source of
                // truth, not a decision. The ✓ printed beside a mark in the
                // PDF is gone; this is the control, not that glyph.
                // Always drawn: hiding it whenever the eraser or the highlight
                // tool was picked up left the teacher with no way to accept a
                // mark and no hint why. Only the Pencil is gated on the tool.
                ForEach(boxes.indices, id: \.self) { index in
                    let box = boxes[index]
                    if let owner = resultsByRef[box.questionRef],
                       let placement = tickPlacements[box.questionRef] {
                        ScoreTickButton(
                            box: box,
                            pageWidth: width,
                            pageHeight: height,
                            placement: placement,
                            onTap: {
                                applyWrittenMark(owner.aiMark, to: box.questionRef)
                            },
                            allowsPencilTap: scoreBoxesInteractive
                        )
                    }
                }

                // A merged run's tick belongs here, above the ink canvas, not
                // with the guide underneath it: the canvas is the page's
                // topmost view, so a control drawn below it never sees a tap.
                mergedTickLayer(
                    groups: mergedGroups,
                    boxes: boxes,
                    placements: tickPlacements,
                    width: width,
                    height: height
                )

                badgeLayer(
                    results: results,
                    mergedRefs: mergedRefs,
                    width: width,
                    height: height,
                    margin: marginForPage,
                    boxRects: boxRects
                )

                annotationLayer(
                    labels: labels,
                    width: width,
                    height: height
                )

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
                        placed: scoreBoxCustomization.totalFrame,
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
                let image = await PDFProcessingService.shared.pageImage(
                    relativePath: page.imageRelativePath,
                    maxPixelSize: PDFProcessingService.storedLongEdge
                )
                guard !Task.isCancelled else { return }
                pageImage = image
                inkMap = nil
                if let image {
                    // Shrinking and thresholding a full page is real work;
                    // it stays off the main actor so opening a paper does not
                    // hitch while the first boxes draw.
                    inkMap = await Task.detached(priority: .utility) {
                        PageInkMap(image: image)
                    }.value
                }
            }
            // The score-box margin and the note placement both read the
            // page's printed lines. Keyed on the page so a recycled view
            // cannot carry one page's OCR onto another.
            .task(id: page.id) {
                pageBlocks = await PageOCRStore.shared.blocks(for: page)
            }
            // The answer areas the vision pass found, so the canvas can
            // outline each answer and put the AI's note beside the writing
            // rather than beside the margin. Cached-first: a page already
            // detected costs a dictionary read, and the store de-dupes
            // in-flight requests so a page stack that lays out twice does not
            // pay for two detections. It returns nil under -uiTesting and
            // -mockMarking, which is why the canvas has to look right with no
            // regions at all.
            .task(id: regionTaskKey) {
                if regionsPageID != page.id {
                    regionsPageID = page.id
                    pageRegions = [:]
                }
                let refs = regionRefs
                guard !refs.isEmpty else { return }
                if let cached = await PageRegionStore.shared.cachedRegions(
                    pageID: page.id,
                    refs: refs
                ) {
                    pageRegions = cached
                }
                if pageRegions.isEmpty,
                   let fresh = await PageRegionStore.shared.regions(
                       pageID: page.id,
                       pageIndex: page.pageIndex,
                       imageRelativePath: page.imageRelativePath,
                       refs: refs
                   ) {
                    pageRegions = fresh
                }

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

    // MARK: Canvas layers

    private func scoreTickPlacements(
        boxes: [ScoreBox],
        groups: [ScoreBoxGroup],
        resultsByRef: [String: QuestionResult],
        width: CGFloat,
        height: CGFloat
    ) -> [String: ScoreTickButton.Placement] {
        let pendingGroups = Set(groups.filter { group in
            group.refs.contains { resultsByRef[$0]?.state == .suggested }
        }.map(\.positionKey))
        let candidates = boxes.filter {
            resultsByRef[$0.questionRef]?.markedByNumber == false || pendingGroups.contains($0.questionRef)
        }
        if !scoreBoxCustomization.isEmpty {
            let safe = ScoreTickButton.safePlacements(
                for: candidates, among: boxes, pageWidth: width, pageHeight: height
            )
            // A page whose boxes the teacher moved can leave no clear slot at
            // all. A bar that overlaps a neighbour is still better than a page
            // with no way to accept anything, so fall back to the plain rule.
            return Dictionary(uniqueKeysWithValues: candidates.map { box in
                (box.questionRef, safe[box.questionRef] ?? ScoreTickButton.placement(
                    for: box, among: boxes, pageWidth: width, pageHeight: height
                ))
            })
        }
        return Dictionary(uniqueKeysWithValues: candidates.map { box in
            (box.questionRef, ScoreTickButton.placement(for: box, among: boxes, pageWidth: width, pageHeight: height))
        })
    }

    @ViewBuilder
    private func mergedGuideLayer(
        groups: [ScoreBoxGroup],
        boxes: [ScoreBox],
        placements: [String: ScoreTickButton.Placement],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let active = !controller.isPanMode && !controller.isBookmarkToolActive
        ForEach(groups, id: \.positionKey) { group in
            if let mergedBox = boxes.first(where: { $0.questionRef == group.positionKey }) {
                MergedScoreBoxGuide(
                    group: group,
                    box: mergedBox,
                    pageWidth: width,
                    pageHeight: height,
                    isActive: active
                )

            }
        }
    }

    /// One tap accepts the AI's mark for every question in a merged run.
    /// The accept control for each merged run, drawn over the ink like every
    /// other tick button so a tap reaches it.
    @ViewBuilder
    private func mergedTickLayer(
        groups: [ScoreBoxGroup],
        boxes: [ScoreBox],
        placements: [String: ScoreTickButton.Placement],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ForEach(groups, id: \.positionKey) { group in
            if let mergedBox = boxes.first(where: { $0.questionRef == group.positionKey }),
               let placement = placements[group.positionKey] {
                ScoreTickButton(
                    box: mergedBox,
                    pageWidth: width,
                    pageHeight: height,
                    placement: placement,
                    onTap: { acceptGroup(group) },
                    allowsPencilTap: scoreBoxesInteractive,
                    questionLabel: group.refs.map(QuestionRef.display).joined(separator: ", ")
                )
            }
        }
    }

    private func acceptGroup(_ group: ScoreBoxGroup) {
        for ref in group.refs {
            guard let result = pageResults.first(where: { $0.questionRef == ref }),
                  result.state == .suggested else { continue }
            applyWrittenMark(result.aiMark, to: ref)
        }
    }

    private func scoreGuideLayer(
        boxes: [ScoreBox],
        resultsByRef: [String: QuestionResult],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ForEach(boxes.indices, id: \.self) { index in
            let box = boxes[index]
            if let result = resultsByRef[box.questionRef] {
                ScoreBoxGuide(
                    box: box,
                    maxMark: result.maxMark,
                    pageWidth: width,
                    pageHeight: height,
                    conflictMark: result.aiMarkConflict,
                    isActive: !controller.isPanMode && !controller.isBookmarkToolActive,
                    isWritten: result.markedByNumber
                )
            }
        }
    }

    @ViewBuilder
    private func badgeLayer(
        results: [QuestionResult],
        mergedRefs: Set<String>,
        width: CGFloat,
        height: CGFloat,
        margin: ScoreBox.Margin,
        boxRects: [String: CGRect]
    ) -> some View {
        ForEach(results.filter { !mergedRefs.contains($0.questionRef) }, id: \.id) { result in
            // The mark sits in the margin beside its own score box — the same
            // rule the feed uses. Parked at the answer's end it landed on the
            // last printed words and on the box.
            AISuggestionBadgeView(
                result: result,
                pageWidth: width,
                pageHeight: height,
                compact: true,
                margin: margin,
                scoreBoxRect: boxRects[result.questionRef]
            )
            // Ghost ink, not a control: the badge sits exactly over the score
            // box, and taking hits meant the box underneath never saw a tap —
            // the reasoning would not open on a question whose AI mark was
            // still undecided, and the tick bar beside it could lose the same
            // touch.
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func annotationLayer(
        labels: [String: MarkLabelLayout.Placement],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        // The AI's note beside each box, above the paper and under the
        // highlights. Dropped rather than allowed to overlap print, ink-guides
        // or the page edge.
        if !labels.isEmpty {
            MarkLabelOverlay(
                labels: labels,
                pageWidth: width,
                pageHeight: height,
                titles: noteTitles,
                tints: noteTints
            )
        }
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

    // MARK: Score boxes

    /// Always the right margin. A teacher marks down the right edge, and a
    /// box that jumps to the left because the printed lines run wide reads as
    /// a different part of the screen; the box shrinks to the free strip
    /// instead of moving.
    private var margin: ScoreBox.Margin { .right }

    // MARK: Visible regions

    /// The marks this page draws. Every verdict is drawn: the Lost/Full filter
    /// and the notes switch left the rail in 1.2, and a paper must not come
    /// back from a stale stored `false` with no control on screen to undo it.
    private var visibleResults: [QuestionResult] {
        pageResults
    }

    /// The rubric's question order, which is the order the region detector is
    /// asked about and the order the cache is keyed on. Falls back to the
    /// page's own results for a paper whose rubric has not been read.
    /// Re-run detection when either the page or the rubric it is asked about
    /// changes. Keying on `page.id` alone missed a rubric that arrived after
    /// the first layout, leaving the page cached under the old ref signature.
    private var regionTaskKey: String {
        page.id.uuidString + "|" + regionRefs.joined(separator: ",")
    }

    private var regionRefs: [String] {
        let specs = page.submission?.assignment?.questionSpecs ?? []
        let refs = specs.sorted { $0.sortOrder < $1.sortOrder }.map(\.questionRef)
        return refs.isEmpty ? pageResults.map(\.questionRef) : refs
    }

    /// The heading on each note: the question's ref, so a comment on a paper
    /// with a dozen boxes still says which question it is about.
    private var noteTitles: [String: String] {
        Dictionary(
            visibleResults.map { ($0.questionRef, QuestionRef.display($0.questionRef)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The heading's colour, from the same verdict the region outline uses.
    private var noteTints: [String: Color] {
        Dictionary(
            visibleResults.map { result in
                let verdict = AnswerRegionVerdict.of(result)
                let value = verdict == .undecided ? result.aiMark : result.finalMark
                return (
                    result.questionRef,
                    AnswerRegionOverlay.tint(value: value, maxValue: result.maxMark)
                )
            },
            uniquingKeysWith: { first, _ in first }
        )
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
        // The box that held the ink names the question.
        guard let target = pageResults.first(where: { $0.questionRef == ref }) else { return }
        guard MarkSettlement.applyWritten(value, to: target) != .ignored else { return }
        MAHaptic.fire(.success)
        MarkingLog.debug("MARK-APPLY-WRITTEN ref=\(target.questionRef) value=\(value)")
        notifyStateChange()
    }

    /// The same, for a merged run: the number settles the whole run.
    private func applyWrittenMark(_ value: Double, to group: ScoreBoxGroup) {
        let members = group.refs.compactMap { ref in
            pageResults.first { $0.questionRef == ref }
        }
        guard MarkSettlement.applyWrittenRun(value, to: members) else { return }
        MAHaptic.fire(.success)
        MarkingLog.debug("MARK-APPLY-WRITTEN group=\(group.id) value=\(value)")
        notifyStateChange()
    }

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
    /// The teacher's own placement from Edit Boxes, page-normalized.
    let placed: CGRect?
    let pageWidth: CGFloat
    let pageHeight: CGFloat

    private var string: String {
        // Once the total has been dragged out of the paper's own field there is
        // no printed "/30" beside it any more, so the number carries its own
        // maximum.
        PaperTotal.text(total: total, maxTotal: maxTotal, field: placed == nil ? field : nil)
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
            textSize: size,
            placed: placed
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

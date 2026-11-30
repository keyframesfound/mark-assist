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
            // A merged run takes one slot in the column, not one per question:
            // its members' hidden boxes were still reserving space, which pushed
            // every box below them further from its own question.
            let provisional = scoreBoxes(for: visibleResults)
            let mergedGroups = ScoreBoxMerge.groups(
                results: visibleResults,
                boxes: provisional,
                sectionHeadingYs: sectionHeadingYs
            )
            let mergedRefs = Set(mergedGroups.flatMap(\.refs))
            let boxes = scoreBoxes(
                for: visibleResults.filter { !mergedRefs.contains($0.questionRef) },
                plus: mergedGroups
            )
            // Settlement keeps a box for every result, including a filtered
            // one: hiding a mark must not make ink written where its box was
            // resolve to a neighbour and rewrite the wrong question.
            let settlementBoxes: [ScoreBox] = scoreBoxes(for: pageResults)
            let marginForPage: ScoreBox.Margin = margin
            let labels: [String: MarkLabelLayout.Placement] = markLabels(
                boxes: boxes,
                results: visibleResults,
                pageWidth: width
            )
            let resultsByRef: [String: QuestionResult] = Dictionary(
                visibleResults.map { ($0.questionRef, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // The badges ask for their box by ref. A dictionary beats a scan
            // per result, and it keeps the body's type-checking under control
            // now that four overlays read the same geometry.
            let boxRects: [String: CGRect] = Dictionary(
                boxes.map { ($0.questionRef, $0.rect) },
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

                // The answer areas sit under their own score boxes and tick
                // buttons: the outline is a wash on the paper, and the box's
                // number, tick and tap target must stay on top of it.
                regionLayer(width: width, height: height, boxes: boxes)

                mergedGuideLayer(groups: mergedGroups, boxes: boxes, width: width, height: height)

                // The score boxes sit on the paper, under the ink: they read
                // as part of the sheet, and a score written over one is still
                // the topmost thing on the page.
                scoreGuideLayer(
                    boxes: boxes,
                    mergedRefs: mergedRefs,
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
                        onWrittenMark: { value, normalized, _ in
                            // The box holding the ink owns the score; only ink
                            // written away from every box falls back to the
                            // nearest row.
                            let ref = settlementBoxes.first {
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
                        scoreBoxes: settlementBoxes,
                        onFingerTap: { normalized in
                            // A finger on the paper: a tap in a score box asks
                            // for that question's reasoning. The canvas is the
                            // page's topmost view, so this always arrives.
                            guard !bookmarkMode,
                                  let box = settlementBoxes.first(where: { $0.rect.contains(normalized) }),
                                  let owner = resultsByRef[box.questionRef]
                            else { return }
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
                        if let owner = resultsByRef[box.questionRef],
                           !mergedRefs.contains(box.questionRef) {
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

                // One tap takes the AI's number as the teacher's own. A
                // finger or the Pencil can press it, and it disappears the
                // moment a number is written — the box is the source of
                // truth, not a decision. The ✓ printed beside a mark in the
                // PDF is gone; this is the control, not that glyph.
                if scoreBoxesInteractive {
                    ForEach(boxes.indices, id: \.self) { index in
                        let box = boxes[index]
                        if let owner = resultsByRef[box.questionRef], !owner.markedByNumber,
                           !mergedRefs.contains(box.questionRef) {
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

                badgeLayer(
                    results: visibleResults,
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

    /// Printed section headings on this page ("Section A Multiple Choice").
    /// A run never merges across one.
    private var sectionHeadingYs: [Double] {
        pageBlocks
            .filter {
                let text = $0.text.lowercased().trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("section") || text.hasPrefix("part")
            }
            .map(\.y)
    }

    /// Runs of one-mark answers whose margin box is merged into one. Marks
    /// themselves are untouched; only the margin consolidates.
    @ViewBuilder
    private func mergedGuideLayer(
        groups: [ScoreBoxGroup],
        boxes: [ScoreBox],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let active = !controller.isPanMode && !controller.isBookmarkToolActive
        ForEach(groups) { group in
            // A merged group behaves like any other mark: the box shows the
            // total, the ✔ below it accepts the AI's marks for every question
            // in the run at once.
            // The column placed this run as one slot; draw it there so it
            // lines up with the boxes above and below it.
            let mergedBox = boxes.first { $0.questionRef == group.id }
                ?? ScoreBox(
                    questionRef: group.id,
                    rect: CGRect(
                        x: group.rect.minX,
                        y: group.anchorY - group.unitHeight / 2,
                        width: group.rect.width,
                        height: group.unitHeight
                    )
                )
            MergedScoreBoxGuide(
                group: group,
                box: mergedBox,
                pageWidth: width,
                pageHeight: height,
                isActive: active
            )
            if scoreBoxesInteractive {
                ScoreTickButton(
                    box: mergedBox,
                    pageWidth: width,
                    pageHeight: height,
                    placement: ScoreTickButton.placement(
                        for: mergedBox,
                        among: boxes,
                        pageWidth: width,
                        pageHeight: height
                    ),
                    onTap: { acceptGroup(group) }
                )
            }
        }
    }

    /// One tap accepts the AI's mark for every question in a merged run.
    private func acceptGroup(_ group: ScoreBoxGroup) {
        for ref in group.refs {
            guard let result = pageResults.first(where: { $0.questionRef == ref }) else { continue }
            applyWrittenMark(result.aiMark, to: ref)
        }
    }

    private func scoreGuideLayer(
        boxes: [ScoreBox],
        mergedRefs: Set<String>,
        resultsByRef: [String: QuestionResult],
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ForEach(boxes.indices, id: \.self) { index in
            let box = boxes[index]
            if mergedRefs.contains(box.questionRef) {
                EmptyView()
            } else {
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
    private func regionLayer(width: CGFloat, height: CGFloat, boxes: [ScoreBox]) -> some View {
        let column = boxes.map { $0.rect.maxX }.max() ?? 0.06
        let marks = showsAnswerAreas ? regionMarks(marginRight: column) : []
        if !marks.isEmpty {
            AnswerRegionOverlay(
                marks: marks,
                pageWidth: width,
                pageHeight: height
            )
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
                labels: showsComments ? labels : [:],
                pageWidth: width,
                pageHeight: height,
                titles: noteTitles,
                tints: noteTints,
                solidRefs: noteRefsOverPrint(labels)
            )
        }
    }

    /// The notes whose frame sits on printed text, measured against the same
    /// OCR lines the placer was given.
    private func noteRefsOverPrint(
        _ labels: [String: MarkLabelLayout.Placement]
    ) -> Set<String> {
        // Ink, not OCR: a note that ended up on the question line has to be
        // solid even when the OCR has not landed yet, which is exactly when a
        // first render happens. OCR blocks and printed glyphs both register.
        guard let inkMap else { return [] }
        return Set(labels.compactMap { ref, placement in
            inkMap.ink(in: placement.frame) > 0 ? ref : nil
        })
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

    /// Always the left margin. The marks are the first thing a teacher reads
    /// down a page, and a column that swaps sides because the printed lines
    /// run wide reads as a different part of the screen; the box shrinks to
    /// the free strip instead of moving.
    private var margin: ScoreBox.Margin { .left }

    /// One square box per mark, in the page's chosen margin. They are
    /// allocated together so neighbouring boxes never overlap, and sit as
    /// close to their own answer as that allows. These mirror what the feed
    /// draws: ink written in one settles that question, ink anywhere else
    /// does not.
    ///
    /// Filtered before allocation, never after: a hidden region's box used to
    /// still reserve its row, which left a gap in the margin where a mark had
    /// been hidden.
    private func scoreBoxes(
        for results: [QuestionResult],
        plus groups: [ScoreBoxGroup] = []
    ) -> [ScoreBox] {
        let size = ScoreBox.sizeForMargin(
            blocks: pageBlocks,
            margin: margin,
            pageAspect: page.height / max(page.width, 1)
        )
        var entries = results.map { ($0.questionRef, $0.anchorY) }
        // Each merged run is one row of the column, sitting at the first
        // question it covers.
        entries += groups.map { ($0.id, $0.anchorY) }
        return ScoreBox.placements(
            for: entries,
            margin: margin,
            size: size,
            // Room for the accept bar in the column's gap. It is a page
            // fraction, not a point height, so the PDF export can ask for the
            // same gap and land on the same square.
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
    }

    private func maxMark(for questionRef: String, in results: [String: QuestionResult]) -> Double {
        results[questionRef]?.maxMark ?? 0
    }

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

    /// The answer areas to outline: a plausible detected box, drawn at the
    /// mark that will be awarded — the AI's proposal until the teacher settles
    /// it, their own number after.
    private func regionMarks(marginRight: CGFloat) -> [AnswerRegionOverlay.Mark] {
        // Re-fit on draw as well as on cache read: the boxes are stored per
        // page, and a page whose OCR arrived after the detection went out with
        // an answer ending a line early.
        // Detection first, per question: a pass can return boxes for some
        // answers and none for others, which used to leave half a page
        // outlined and half bare with no explanation. Any question the pass
        // skipped gets a conservative box around the AI's own anchor.
        var stored = pageRegions
        let fallbacks = AnswerRegionFallback.regions(for: visibleResults)
        for (ref, fallback) in fallbacks {
            guard let detected = stored[ref] else {
                // The pass skipped this question entirely: the anchor is the
                // only hint the page has left.
                stored[ref] = fallback
                continue
            }
            // Detection is kept whenever it found *something*, however coarse:
            // the refiner fits every box to the ink below, and a detected box
            // that merely runs wide becomes tight there. Only a box that
            // swallowed the page is worth discarding outright.
            if detected.answerBox.w > AnswerRegionRefiner.widestPlausible
                || detected.answerBox.h > AnswerRegionRefiner.tallestPlausible {
                stored[ref] = fallback
            }
        }
        let refined = Dictionary(
            AnswerRegionRefiner.refine(Array(stored.values), ocrBlocks: pageBlocks)
                .map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return visibleResults.compactMap { result in
            guard let region = refined[result.questionRef],
                  region.answerBox.isPlausible
            else { return nil }
            let verdict = AnswerRegionVerdict.of(result)
            return AnswerRegionOverlay.Mark(
                ref: result.questionRef,
                box: AnswerRegionOverlay.clampedOffLeft(
                    region.answerBox,
                    marginRight: marginRight
                ),
                verdict: verdict,
                value: verdict == .undecided ? result.aiMark : result.finalMark,
                maxValue: result.maxMark
            )
        }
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

    /// The notes for this page. Both a decided mark and a still-undecided one
    /// carry the AI's reasoning; the label does not change with the verdict,
    /// only the score box's colour does.
    private func markLabels(
        boxes: [ScoreBox],
        results: [QuestionResult],
        pageWidth: CGFloat
    ) -> [String: MarkLabelLayout.Placement] {
        guard !results.isEmpty else { return [:] }
        var texts: [String: String] = [:]
        for result in results {
            // Options and one-line answers get no note: the score box is the
            // whole message there.
            let region = pageRegions[result.questionRef]?.answerBox
            guard MarkLabelLayout.wantsNote(maxMark: result.maxMark, region: region)
            else { continue }
            let raw = result.aiFeedback.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let verdict = AnswerRegionVerdict.of(result)
            let value = verdict == .undecided ? result.aiMark : result.finalMark
            let lost = result.maxMark > 0 && value < result.maxMark - 0.001
            if texts[result.questionRef] == nil {
                texts[result.questionRef] = MarkLabelLayout.noteHeadline(raw, lost: lost)
            }
        }
        guard !texts.isEmpty else { return [:] }
        // The note is measured against the answer area the vision pass found,
        // not against the margin square: a note parked beside the score box
        // reads as part of the margin, while a note beside the writing reads
        // as a comment on it. A question with no region keeps its box, so the
        // rule degrades to exactly the old one.
        let noteBoxes: [ScoreBox] = results.compactMap { result in
            if let region = pageRegions[result.questionRef] {
                return ScoreBox(questionRef: result.questionRef, rect: region.answerBox.cgRect)
            }
            return boxes.first { $0.questionRef == result.questionRef }
        }
        guard !noteBoxes.isEmpty else { return [:] }
        // Where the answer ends: the ink search measures every candidate
        // against this point, so a note lands beside the writing rather than
        // beside the margin.
        // The comment sits just past the answer's right edge; the score box
        // in the left margin already carries the ref and the number.
        let anchors = Dictionary(results.map { result in
            if let region = pageRegions[result.questionRef] {
                return (
                    result.questionRef,
                    CGPoint(
                        x: region.answerBox.maxX + 0.004,
                        y: region.answerBox.midY
                    )
                )
            }
            return (result.questionRef, CGPoint(x: result.anchorX, y: result.anchorY))
        }, uniquingKeysWith: { first, _ in first })
        return MarkLabelLayout.placements(
            pageAspect: page.height / max(page.width, 1),
            boxes: noteBoxes,
            texts: texts,
            ocrBlocks: pageBlocks,
            printedBlocks: printedBlocks(pageBlocks),
            // The score column sits on the left, so a note starts to the
            // right of it: a comment under the marks reads as part of the
            // margin.
            pageMargins: {
                let margins = MarkLabelLayout.pageMargins(for: pageBlocks)
                let column = boxes.map(\.rect.maxX).max() ?? 0
                return (left: max(margins.left, column + 0.008), right: margins.right)
            }(),
            ink: inkMap,
            answerAnchors: anchors,
            obstacles: boxes.map(\.rect)
        )
    }

    /// The OCR lines that are the paper's print, not the student's pen.
    ///
    /// OCR reads handwriting as text, so a note placed by the ink search would
    /// otherwise treat the student's own answer as printable space and land on
    /// top of it. A line that falls inside an answer region is writing; every
    /// other line is the sheet.
    ///
    /// The zone is the fitted box *plus a line below it*. A box stops at the
    /// writing it recognised, and the next handwritten line is often the one
    /// OCR merged with the printed question under it — reading only the box
    /// left that line looking like print, and notes parked on the student's
    /// last line.
    private func printedBlocks(_ blocks: [OCRTextBlock]) -> [OCRTextBlock] {
        let answers = pageRegions.values.map { region in
            let box = region.answerBox
            return CGRect(
                x: box.x,
                y: box.y,
                width: box.w,
                height: box.h + 0.055
            )
        }
        return blocks.filter { block in
            let rect = CGRect(x: block.x, y: block.y, width: block.width, height: block.height)
            let area = max(rect.width * rect.height, 0.0001)
            return !answers.contains { answer in
                let overlap = rect.intersection(answer)
                guard !overlap.isNull, !overlap.isEmpty else { return false }
                return (overlap.width * overlap.height) / area > 0.2
            }
        }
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

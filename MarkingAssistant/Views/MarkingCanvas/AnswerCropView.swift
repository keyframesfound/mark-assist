import PencilKit
import SwiftUI
import UIKit

/// One student's answer to one question, cut out of their page.
///
/// The page is drawn at full card width and clipped to the band, so every
/// coordinate inside (the mark's anchor, the ink's offsets, the drag
/// translation) stays in ordinary page space — nothing is rescaled, and the
/// handwriting appears at roughly the size it was written. Zooming the feed
/// redraws the band wider and lets the card pan horizontally, so the answer
/// and its ink magnify together without touching the rest of the feed.
struct AnswerCropView: View {
    let page: SubmissionPage
    let band: CropBand
    let results: [QuestionResult]
    /// The vision pass's answer areas for this page, keyed by question ref.
    /// Empty until detection lands — and empty for good on a paper the pass
    /// could not read, which simply leaves the margin boxes on their own.
    var regions: [String: QuestionRegion] = [:]
    /// This page's OCR lines — they decide which margin is clear.
    let pageBlocks: [OCRTextBlock]
    /// The paper's display switches, passed down from the feed.
    var showsComments: Bool = true
    var showsAnswerAreas: Bool = true
    /// False until the section's OCR has landed. The box geometry is derived
    /// from `pageBlocks`, so a field mounted before then would move out from
    /// under the Pencil mid-stroke.
    var isGeometrySettled: Bool = true
    /// Highlights on this page that cross the crop. They move and delete like
    /// the ones on the Full Paper screen, but only the part inside the band is
    /// shown.
    let bookmarks: [BookmarkRect]
    let flashMarkID: UUID?
    let flashToken: Int
    @ObservedObject var controller: CanvasToolController
    var zoom: CGFloat = 1
    let onInkChanged: () -> Void
    let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint) -> Void
    /// `(questionRef, value)` — the box that was written in names the mark.
    let onWrittenMark: (String, Double) -> Void
    /// Ticks still on the page after an erase (page-normalized centres), plus
    /// the score boxes that no longer hold ink.
    let onTickInkChanged: ([CGPoint], Set<String>) -> Void
    /// A score box was tapped — open this mark's reasoning in the sidebar.
    let onShowReasoning: (QuestionResult) -> Void
    let onDragCommit: () -> Void
    /// A highlight was dragged out over the crop — the rect is page-normalized.
    let onCreateBookmark: (CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    let onMoveBookmark: (BookmarkRect) -> Void
    let onEditNoteBookmark: (BookmarkRect) -> Void

    @State private var dragStarts: [UUID: CGPoint] = [:]
    /// The card's score boxes share one writing session, so moving between
    /// them hands the Pencil over inside this card and never to another.
    @State private var scribbleSession = ScribbleSession()
    /// Where a mark sits while it is being dragged. The model is only written
    /// when the drag ends: a write per sample re-ran every view observing the
    /// result — and the whole card's layout with it — at touch rate.
    @State private var draftAnchors: [UUID: CGPoint] = [:]
    /// The page's ink map, so a note can find white space inside the band the
    /// same way it does on the full paper. Loaded once per page.
    @State private var inkMap: PageInkMap?

    private var pageAspect: CGFloat {
        page.height / max(page.width, 1)
    }

    private var aspect: CGFloat {
        max(CGFloat(band.height) * pageAspect * max(zoom, 1), 0.02)
    }

    private var bookmarkMode: Bool {
        controller.isBookmarkToolActive
    }

    /// True while the score boxes are live controls rather than page ink.
    ///
    /// Pan mode no longer switches them off: a Pencil inside a score box is
    /// always a score, and fingers still navigate because the feed's scroll
    /// view ignores Pencil touches outright.
    private var scoreBoxesInteractive: Bool {
        !controller.isBookmarkToolActive && controller.selectedTool != .eraser
    }

    /// Read the revision so a Scribble-availability flip re-renders this card;
    /// the answer itself is read live and never stored.
    private var scribbleAvailableNow: Bool {
        _ = ScribbleSupport.shared.revision
        return ScribbleSupport.isAvailable
    }

    /// The box geometry comes from this page's OCR, so the field may only
    /// mount once that read has landed.
    private var scribbleFieldsMounted: Bool {
        scoreBoxesInteractive && isGeometrySettled && scribbleAvailableNow
    }

    /// Always the right margin, the same side as the full paper: a mark that
    /// changes side between the crop and the sheet is the same mark in two
    /// places.
    private var margin: ScoreBox.Margin { .right }

    /// The rows the answers and their boxes actually occupy. Headings and
    /// "(3 marks)" sit well above them and must not push the boxes left.
    private var scoreAnchorRange: ClosedRange<Double>? {
        let anchors = visibleResults.map(\.anchorY)
        guard let low = anchors.min(), let high = anchors.max() else { return nil }
        let pad = Double(ScoreBox.height) * 1.5
        return (low - pad)...(high + pad)
    }

    // MARK: Visible regions

    /// The marks this crop draws. Every verdict is drawn: the Lost/Full filter
    /// left the rail in 1.2, so a stale stored `false` must not hide a crop's
    /// regions with no on-screen control to bring them back.
    private var visibleResults: [QuestionResult] {
        results
    }

    /// The heading on each note: the question's ref, so a crop holding three
    /// boxes still says which question a comment is about.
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

    var body: some View {
        GeometryReader { geo in
            let viewportWidth = geo.size.width
            let contentWidth = viewportWidth * max(zoom, 1)
            let pageHeight = contentWidth * pageAspect
            let cropHeight = max(CGFloat(band.height) * pageHeight, 1)

            Group {
                if zoom > 1.001 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        content(width: contentWidth, pageHeight: pageHeight, cropHeight: cropHeight)
                    }
                } else {
                    content(width: contentWidth, pageHeight: pageHeight, cropHeight: cropHeight)
                }
            }
            .frame(width: viewportWidth, height: cropHeight)
        }
        .aspectRatio(1 / aspect, contentMode: .fit)
        // The crop only needs enough resolution to answer "is this spot
        // blank", so it is decoded small and thresholded off the main actor.
        .task(id: page.id) {
            inkMap = nil
            guard let image = await PDFProcessingService.shared.pageImage(
                relativePath: page.imageRelativePath,
                maxPixelSize: 900
            ) else { return }
            inkMap = await Task.detached(priority: .utility) {
                PageInkMap(image: image)
            }.value
        }
    }

    private func content(width: CGFloat, pageHeight: CGFloat, cropHeight: CGFloat) -> some View {
        // One box per question the crop covers, allocated together so a crop
        // holding 1(b)(i), (ii) and (iii) gets three boxes down the margin
        // instead of three boxes on top of each other. Ink written inside a
        // box settles that question; ink anywhere else in the crop is
        // annotation. The margin is chosen per page: right where the page
        // leaves room there, left when it does not.
        let boxSize = ScoreBox.sizeForMargin(
            blocks: pageBlocks,
            band: band,
            margin: margin,
            anchorRange: scoreAnchorRange,
            pageAspect: pageAspect
        )
        // Display only: a hidden result reserves no box, so the margin has
        // no gap where a mark was filtered out.
        let displayResults = visibleResults
        let scoreBoxes = ScoreBox.placements(
            // Boxes follow the drag's live anchor, so the mark stays in its
            // box without touching the model.
            for: displayResults.map { (questionRef: $0.questionRef, anchorY: Double(anchor(for: $0).y)) },
            band: band,
            margin: margin,
            size: boxSize,
            // Room for the accept bar in the column's gap, as a page
            // fraction so the PDF export can match it.
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
        // Settlement keeps a box for every result, including a filtered one:
        // hiding a mark must not make ink written where its box was resolve
        // to a neighbour and rewrite the wrong question.
        let settlementBoxes = ScoreBox.placements(
            for: results.map { (questionRef: $0.questionRef, anchorY: Double(anchor(for: $0).y)) },
            band: band,
            margin: margin,
            size: boxSize,
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
        func result(_ ref: String) -> QuestionResult? {
            displayResults.first { $0.questionRef == ref }
        }
        func box(for result: QuestionResult) -> ScoreBox? {
            scoreBoxes.first { $0.questionRef == result.questionRef }
        }
        let resolvedRegions = showsAnswerAreas || showsComments
            ? AnswerRegionRefiner.resolve(
                detected: regions,
                fallbacks: AnswerRegionFallback.regions(for: displayResults.filter {
                    $0.pageIndex == page.pageIndex
                }),
                ocrBlocks: pageBlocks
            )
            : [:]
        let labels = showsComments ? MarkLabelLayout.feedbackPlacements(
            results: displayResults.filter { $0.pageIndex == page.pageIndex || resolvedRegions[$0.questionRef] != nil },
            regions: resolvedRegions, detected: regions,
            scoreBoxes: scoreBoxes, ocrBlocks: pageBlocks, ink: inkMap, pageAspect: pageAspect,
            band: CGFloat(band.top)...CGFloat(band.bottom)
        ) : [:]
        let marks = showsAnswerAreas ? AnswerRegionOverlay.marks(
            results: displayResults, regions: resolvedRegions,
            marginLeft: scoreBoxes.map { $0.rect.minX }.min() ?? 0.94
        ) : []

        return ZStack(alignment: .topLeading) {
            CropImageView(page: page, band: band, width: width)
                .frame(width: width, height: cropHeight)
                .clipped()

            ForEach(scoreBoxes, id: \.questionRef) { box in
                let owner = result(box.questionRef)
                ScoreBoxGuide(
                    box: box,
                    maxMark: owner?.maxMark ?? 0,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    conflictMark: owner?.aiMarkConflict,
                    isActive: !controller.isPanMode && !controller.isBookmarkToolActive,
                    isWritten: owner?.markedByNumber == true,
                    pageOffsetY: -CGFloat(band.top) * pageHeight
                )
            }

            inkLayer(
                width: width,
                pageHeight: pageHeight,
                cropHeight: cropHeight,
                scoreBoxes: settlementBoxes,
                onFingerTap: { normalized in
                    guard !bookmarkMode,
                          let box = settlementBoxes.first(where: { $0.rect.contains(normalized) }),
                          let owner = results.first(where: { $0.questionRef == box.questionRef })
                    else { return }
                    onShowReasoning(owner)
                }
            )

            // Scribble lives on each box: the score is read as text the moment
            // the pen lifts, with no recognition wait at all.
            if scribbleFieldsMounted {
                ForEach(scoreBoxes, id: \.questionRef) { box in
                    if let owner = result(box.questionRef) {
                        ScoreScribbleBox(
                            box: box,
                            session: scribbleSession,
                            maxMark: owner.maxMark,
                            pageOffsetY: -CGFloat(band.top) * pageHeight,
                            pageWidth: width,
                            pageHeight: pageHeight,
                            // The field belongs to this box, so the mark is this
                            // box's — no guessing from where the ink ended up.
                            onScore: { value in
                                onWrittenMark(box.questionRef, value)
                            }
                        )
                    }
                }
            }

            // One tap takes the AI's number as the teacher's own. A finger or
            // the Pencil can press it, and it disappears the moment a number
            // is written.
            if scoreBoxesInteractive {
                ForEach(scoreBoxes, id: \.questionRef) { box in
                    if let owner = result(box.questionRef), !owner.markedByNumber {
                        ScoreTickButton(
                            box: box,
                            pageWidth: width,
                            pageHeight: pageHeight,
                            pageOffsetY: -CGFloat(band.top) * pageHeight,
                            placement: ScoreTickButton.placement(
                                for: box,
                                among: scoreBoxes,
                                pageWidth: width,
                                pageHeight: pageHeight
                            ),
                            onTap: {
                                onWrittenMark(box.questionRef, owner.aiMark)
                            }
                        )
                    }
                }
            }

            // The detected answer area itself, outlined and labelled with
            // the mark it earned — the feed's half of the review canvas. The
            // band's offset puts it on the same page coordinates the score
            // boxes use.
            if !marks.isEmpty {
                AnswerRegionOverlay(
                    marks: marks,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    pageOffsetY: -CGFloat(band.top) * pageHeight
                )
            }

            // The AI's note beside each box, above the crop and under the
            // highlights. The band's offset puts it on the same page
            // coordinates the score boxes use.
            if !labels.isEmpty {
                MarkLabelOverlay(
                    labels: labels,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    pageOffsetY: -CGFloat(band.top) * pageHeight,
                    titles: noteTitles,
                    tints: noteTints
                )
            }

            // Draw the highlight before the existing ones so a drag starting
            // on a highlight moves it instead of drawing a second rectangle.
            if bookmarkMode {
                BookmarkCaptureSurface { rect in
                    onCreateBookmark(
                        band.pageRect(
                            forCropRect: rect,
                            cropSize: CGSize(width: width, height: cropHeight)
                        )
                    )
                }
                .frame(width: width, height: cropHeight)
            }

            ForEach(visibleBookmarks, id: \.id) { bookmark in
                BookmarkOverlayView(
                    bookmark: bookmark,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    onDelete: { onDeleteBookmark(bookmark) },
                    onEditNote: { onEditNoteBookmark(bookmark) },
                    onCommit: { onMoveBookmark(bookmark) }
                )
                // The overlay positions itself on the whole page; the crop
                // shows the page from its band's top down.
                .offset(y: -CGFloat(band.top) * pageHeight)
                // The highlight tool is one mode now: a Pencil stroke creates
                // a highlight, a Pencil drag on an existing one moves it, a
                // finger only navigates.
                .allowsHitTesting(bookmarkMode)
            }

            ForEach(displayResults, id: \.id) { result in
                AISuggestionBadgeView(
                    result: result,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    cropTop: band.top,
                    visibleHeight: cropHeight,
                    compact: true,
                    margin: margin,
                    scoreBoxRect: box(for: result)?.rect,
                    onDragMark: { translation in
                        move(result, by: translation, pageWidth: width, pageHeight: pageHeight)
                    },
                    onDragEnded: {
                        commitMove(result)
                    },
                    identifierSuffix: "-\(page.submission?.studentName ?? "")"
                )
                // The ink is drawn over the score box, and taking hits meant
                // the box underneath never saw a finger: tapping a question
                // whose AI mark was still a suggestion opened nothing. The
                // drag-to-reposition is the price of that; a tap on the box is
                // the thing a teacher does constantly.
                .allowsHitTesting(false)
            }

            if let flashMarkID,
               let target = results.first(where: { $0.id == flashMarkID }) {
                MarkFlashRing(token: flashToken, diameter: 92)
                    .position(
                        x: CGFloat(target.anchorX) * width,
                        y: (CGFloat(target.anchorY) - CGFloat(band.top)) * pageHeight
                    )
            }
        }
        .frame(width: width, height: cropHeight, alignment: .topLeading)
        .clipped()
    }

    /// The ink Scribble consumed stays on the page.
    private func commitScribbleInk(_ lines: [[CGPoint]], box: ScoreBox) {
        // Snapshot on the main actor, append off it: decoding and re-encoding
        // the page's whole drawing is the heaviest thing in this path, and it
        // used to run inside the pen-lift callback — where it ate the next
        // box's first strokes.
        let existing = page.pkDrawingData
        let pageWidth = page.width
        let pageHeight = page.height
        let pageID = page.id
        let ink = controller.style(for: controller.selectedTool).pkInk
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
                onInkChanged()
                NotificationCenter.default.post(
                    name: .pageInkChanged,
                    object: pageID,
                    userInfo: ["data": data, "source": UUID()]
                )
            }
        }
    }

    /// Highlights that reach into this crop.
    private var visibleBookmarks: [BookmarkRect] {
        bookmarks.filter {
            band.intersects(originY: $0.originY, rectHeight: $0.height)
        }
    }

    /// Ink belongs to the page, not to the crop: the canvas is the whole
    /// page's canvas, slid up so the band is what shows. A tick drawn here
    /// lands in exactly the same coordinates as on the Full Paper screen (and
    /// in the exported PDF). In scroll mode a rendered image stands in for
    /// the live canvas.
    @ViewBuilder
    private func inkLayer(
        width: CGFloat,
        pageHeight: CGFloat,
        cropHeight: CGFloat,
        scoreBoxes: [ScoreBox],
        onFingerTap: @escaping (CGPoint) -> Void
    ) -> some View {
        // Always the live canvas: the preview substitution dimmed the ink the
        // moment the scroll tool was picked.
        do {
            CanvasPageView(
                page: page,
                controller: controller,
                onDrawingChanged: { data in
                    page.pkDrawingData = data
                    onInkChanged()
                },
                onMarkGesture: { verdict, normalized, _ in
                    onMarkGesture(verdict, normalized)
                },
                onWrittenMark: onWrittenMark,
                onTickInkChanged: onTickInkChanged,
                scoreBoxes: scoreBoxes,
                fingerDrawing: false,
                // The canvas keeps page coordinates, but its window is only
                // the band: page-sized hit areas were covering the feed.
                visibleBand: band.top...band.bottom,
                onFingerTap: onFingerTap
            )
            .id(page.id)
            .frame(width: width, height: cropHeight)
        }
    }

    /// Marks move inside their own crop: the band is what the teacher can see,
    /// so dragging one out of it would hide it.
    private func move(
        _ result: QuestionResult,
        by translation: CGSize,
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) {
        if dragStarts[result.id] == nil {
            dragStarts[result.id] = CGPoint(x: result.anchorX, y: result.anchorY)
        }
        guard let start = dragStarts[result.id] else { return }
        let dx = translation.width / max(pageWidth, 1)
        let dy = translation.height / max(pageHeight, 1)
        draftAnchors[result.id] = CGPoint(
            x: min(max(start.x + dx, 0.03), 0.97),
            y: min(max(start.y + dy, band.top + 0.004), band.bottom - 0.004)
        )
    }

    /// The drag is over: write its final anchor exactly once, then report the
    /// move. A gesture that never moved writes nothing.
    private func commitMove(_ result: QuestionResult) {
        if let draft = draftAnchors[result.id] {
            result.anchorX = Double(draft.x)
            result.anchorY = Double(draft.y)
        }
        draftAnchors[result.id] = nil
        dragStarts[result.id] = nil
        onDragCommit()
    }

    /// Where a mark is drawn: the drag's live anchor while it moves, the
    /// model's anchor otherwise.
    private func anchor(for result: QuestionResult) -> CGPoint {
        draftAnchors[result.id] ?? CGPoint(x: result.anchorX, y: result.anchorY)
    }
}

/// The band's pixels: a stored-JPEG preview first, then the rendered crop.
private struct CropImageView: View {
    let page: SubmissionPage
    let band: CropBand
    let width: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: LoadedImage?

    private struct Request: Equatable {
        let source: CropImageCache.Source
        let band: CropBand
        let pixelWidth: Int

        func matchesContent(of other: Request) -> Bool {
            source == other.source && band.top == other.band.top && band.bottom == other.band.bottom
        }
    }

    private struct LoadedImage {
        let request: Request
        let image: UIImage
        let isPreview: Bool
    }

    var body: some View {
        let request = Request(
            source: CropImageCache.Source(page: page),
            band: band,
            pixelWidth: CropImageCache.pixelWidth(for: width, scale: displayScale)
        )
        ZStack {
            if let loaded, request.matchesContent(of: loaded.request) {
                Image(uiImage: loaded.image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Rectangle()
                    .fill(MAColor.surfaceContainer)
                    .overlay {
                        InkSettleDots(color: MAColor.primary, size: 6)
                    }
            }
        }
        .clipped()
        .task(id: request) { await load(request) }
    }

    private func load(_ request: Request) async {
        if let loaded, request.matchesContent(of: loaded.request) {
            if !loaded.isPreview && loaded.request.pixelWidth >= request.pixelWidth { return }
        } else if let preview = await CropImageCache.shared.preview(for: request.source, band: request.band) {
            guard !Task.isCancelled else { return }
            loaded = LoadedImage(request: request, image: preview, isPreview: true)
        }
        // Let resizing settle before rasterising a higher-resolution crop.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        let rendered = await CropImageCache.shared.image(
            for: request.source, band: request.band, pixelWidth: request.pixelWidth
        )
        guard !Task.isCancelled, let rendered else { return }
        if let loaded, request.matchesContent(of: loaded.request), loaded.image.size.width > rendered.size.width {
            // The stored preview may already have more pixels than the card needs.
            self.loaded = LoadedImage(request: request, image: loaded.image, isPreview: false)
            return
        }
        withAnimation(.easeOut(duration: 0.18)) {
            loaded = LoadedImage(request: request, image: rendered, isPreview: false)
        }
    }
}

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
    let controller: CanvasToolController
    let bookmarkMode: Bool
    /// The marks and highlights that belong to THIS page's student.
    let pageResults: [QuestionResult]
    let pageBookmarks: [BookmarkRect]
    /// A mark to flash after a sidebar jump.
    var flashMarkID: UUID?
    var flashToken: Int = 0
    /// Fires after a decision or fresh ink — carries the submission that owns
    /// the page (question mode shows several students at once).
    let onStateChange: (Submission) -> Void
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

                CanvasPageView(
                    page: page,
                    controller: controller,
                    onDrawingChanged: { data in
                        page.pkDrawingData = data
                        // Fresh ink belongs to the exported paper, so let the
                        // workspace persist it and refresh the Drive copy.
                        notifyStateChange()
                    },
                    onMarkGesture: { verdict, normalized, _ in
                        // Distance to a mark is measured in screen points, not
                        // in the canvas's page-image coordinate space.
                        applyMarkGesture(
                            verdict,
                            at: normalized,
                            pageSize: CGSize(width: width, height: height)
                        )
                    },
                    onWrittenMark: { value, normalized, _ in
                        applyWrittenMark(
                            value,
                            at: normalized,
                            pageSize: CGSize(width: width, height: height)
                        )
                    }
                )
                // The canvas lives in the page image's own coordinate space
                // (1 pt = 1 px), so strokes mean the same thing on the paper,
                // in the feed's crops, and in the exported PDF. SwiftUI scales
                // it down to the on-screen page.
                .frame(width: page.width, height: page.height)
                .scaleEffect(width / max(page.width, 1), anchor: .topLeading)
                .allowsHitTesting(!bookmarkMode)

                ForEach(pageResults, id: \.id) { result in
                    AISuggestionBadgeView(
                        result: result,
                        pageWidth: width,
                        pageHeight: height,
                        onStateChange: notifyStateChange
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
                }

                if let flashMarkID,
                   let target = pageResults.first(where: { $0.id == flashMarkID }) {
                    MarkFlashRing(token: flashToken, diameter: 96)
                        .position(
                            x: CGFloat(target.anchorX) * width,
                            y: CGFloat(target.anchorY) * height
                        )
                }

                if bookmarkMode {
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

    private func deleteBookmark(_ bookmark: BookmarkRect) {
        onDeleteBookmark(bookmark)
    }

    /// The teacher drew a tick or cross on the paper. `MarkSettlement` owns
    /// what each glyph means, so the feed and the paper can't disagree.
    private func applyMarkGesture(
        _ verdict: MarkGestureClassifier.Verdict,
        at normalized: CGPoint,
        pageSize: CGSize
    ) {
        guard verdict != .none,
              let target = nearestGestureTarget(at: normalized, pageSize: pageSize) else { return }

        switch verdict {
        case .tick:
            switch MarkSettlement.applyTick(to: target) {
            case .declinedSuggestion, .crossedOut:
                MAHaptic.fire(.warning)
            case .ignored:
                return
            default:
                MAHaptic.fire(.success)
            }
        case .cross:
            MarkSettlement.applyCross(to: target)
            MAHaptic.fire(.warning)
        case .none:
            return
        }
        notifyStateChange()
    }

    /// The teacher wrote a number beside a question — Vision read it; the
    /// nearest question takes that value outright. Unlike a tick, a written
    /// number may rewrite a mark the teacher already accepted: correcting
    /// "2" to "3" is the same gesture as writing it the first time.
    private func applyWrittenMark(
        _ value: Double,
        at normalized: CGPoint,
        pageSize: CGSize
    ) {
        guard let target = nearestGestureTarget(
            at: normalized,
            pageSize: pageSize,
            includeConfirmed: true
        ) else { return }
        guard MarkSettlement.applyWritten(value, to: target) != .ignored else { return }
        MAHaptic.fire(.success)
        NSLog("MARK-APPLY-WRITTEN ref=%@ value=%.0f", target.questionRef, value)
        notifyStateChange()
    }

    /// Questions ink can still settle: awaiting a decision, or already marked
    /// by hand (so more ticks keep counting). Button decisions close them to
    /// ticks and crosses; a written number opens them again.
    private func nearestGestureTarget(
        at normalized: CGPoint,
        pageSize: CGSize,
        includeConfirmed: Bool = false
    ) -> QuestionResult? {
        let candidates = pageResults.filter {
            $0.state == .suggested || $0.state == .rejected || $0.markedByHand
                || (includeConfirmed && $0.state == .confirmed)
        }
        let nearest = candidates.min { a, b in
            distance(from: normalized, to: a, pageSize: pageSize)
                < distance(from: normalized, to: b, pageSize: pageSize)
        }
        guard let nearest else { return nil }
        // Only apply when the ink landed near the question's badge.
        let distanceValue = distance(from: normalized, to: nearest, pageSize: pageSize)
        guard distanceValue < 160 else { return nil }
        return nearest
    }

    private func distance(from point: CGPoint, to result: QuestionResult, pageSize: CGSize) -> CGFloat {
        let dx = (CGFloat(result.anchorX) - point.x) * pageSize.width
        let dy = (CGFloat(result.anchorY) - point.y) * pageSize.height
        return sqrt(dx * dx + dy * dy)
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

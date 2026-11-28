import SwiftUI

/// One page-slice of a card's crop.
///
/// A teacher's crop can run over a page break. Each page keeps its own band,
/// so the card stacks the slices in order and still reads as one answer — and
/// each slice carries only the marks that live on its page.
struct AnswerSlice: Identifiable {
    let id: String
    let page: SubmissionPage
    let band: CropBand
    let results: [QuestionResult]
    /// This page's detected answer areas, keyed by question ref. Display
    /// geometry only — the marks themselves live in `results`.
    var regions: [String: QuestionRegion] = [:]
    let pageBlocks: [OCRTextBlock]
    let bookmarks: [BookmarkRect]
    /// False until the section's OCR has landed. The score-box geometry is
    /// derived from `pageBlocks`, so a writing field mounted before then would
    /// move out from under the Pencil mid-stroke.
    var isGeometrySettled: Bool = true
}

/// One student's answer to what a section is about — one rubric row in the
/// plain feed, or every row inside one of the teacher's crops — their name as
/// the card's title, the cropped answer underneath, and the marks sitting on
/// it.
///
/// Every student gets a card, including the ones who never uploaded a page or
/// whose page has no answer for this question. A class list with holes in it
/// is how teachers lose track of who still owes work.
struct StudentAnswerCard: View {
    let submission: Submission
    /// Rubric rows this card decides: one, or all of a crop's rows.
    let refs: [String]
    /// The marks those rows add up to.
    let totalMax: Double
    let slices: [AnswerSlice]
    /// The AI's one-line note beside each score box, as the assignment's
    /// toolbar toggle set it.
    var showsMarkLabels: Bool = true
    /// False until the section's OCR has landed — see `AnswerSlice`.
    var isGeometrySettled: Bool = true
    let flashToken: Int
    /// Set when a sidebar jump landed on one of this card's marks.
    let flashedMarkID: UUID?
    @ObservedObject var controller: CanvasToolController
    var zoom: CGFloat = 1
    let onInkChanged: () -> Void
    let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint) -> Void
    let onWrittenMark: (String, Double) -> Void
    let onTickInkChanged: ([CGPoint], Set<String>) -> Void
    var onShowReasoning: (QuestionResult) -> Void = { _ in }
    let onDragCommit: () -> Void
    /// A highlight was dragged out over a slice — the page index and the
    /// page-normalized rect.
    let onCreateBookmark: (Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    let onMoveBookmark: (BookmarkRect) -> Void
    let onEditNoteBookmark: (BookmarkRect) -> Void

    private var results: [QuestionResult] {
        slices.flatMap(\.results)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if slices.isEmpty {
                missingAnswer
            } else {
                ForEach(slices) { slice in
                    Divider().overlay(MAColor.hairline)
                    AnswerCropView(
                        page: slice.page,
                        band: slice.band,
                        results: slice.results,
                        regions: slice.regions,
                        pageBlocks: slice.pageBlocks,
                        showsMarkLabels: showsMarkLabels,
                        isGeometrySettled: slice.isGeometrySettled,
                        bookmarks: slice.bookmarks,
                        flashMarkID: flashedMarkID,
                        flashToken: flashToken,
                        controller: controller,
                        zoom: zoom,
                        onInkChanged: onInkChanged,
                        onMarkGesture: onMarkGesture,
                        onWrittenMark: onWrittenMark,
                        onTickInkChanged: onTickInkChanged,
                        onShowReasoning: onShowReasoning,
                        onDragCommit: onDragCommit,
                        onCreateBookmark: { rect in
                            onCreateBookmark(slice.page.pageIndex, rect)
                        },
                        onDeleteBookmark: onDeleteBookmark,
                        onMoveBookmark: onMoveBookmark,
                        onEditNoteBookmark: onEditNoteBookmark
                    )
                }
            }
        }
        .background(MAColor.surfaceLowest)
        .clipShape(RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
                .strokeBorder(MAColor.outlineVariant.opacity(0.4), lineWidth: 0.5)
        }
        .shadow(color: MAShadow.tint.opacity(0.06), radius: 6, x: 0, y: 2)
        .cardFlash(token: flashToken)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answerCard-\(refs.first ?? "")-\(submission.studentName)")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Text(submission.studentName)
                .font(.maLabelMD)
                .foregroundStyle(MAColor.onSurface)
                .lineLimit(1)

            if refs.count > 1 {
                Text("\(refs.count) questions")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.outline)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
            scoreChip
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var scoreChip: some View {
        if slices.isEmpty, results.isEmpty {
            Text(slices.isEmpty ? "No answer" : "Not marked")
                .font(.maLabelSM)
                .foregroundStyle(MAColor.outline)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MAColor.surfaceContainer, in: Capsule())
        } else if totalMax > 0 && !refs.isEmpty {
            HStack(spacing: 6) {
                if let conflict = results.compactMap(\.aiMarkConflict).first {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text("AI \(Format.mark(conflict))")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .strikethrough()
                    }
                    .foregroundStyle(MAColor.warning)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(MAColor.warningContainer, in: Capsule())
                    .accessibilityLabel("Score box overrides the approved AI mark of \(Format.mark(conflict))")
                    .accessibilityIdentifier("aiConflict-\(refs.first ?? "")-\(submission.studentName)")
                }

                HStack(spacing: 5) {
                    if pendingCount > 0 {
                        Text("AI")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(MAColor.onPrimary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(MAInk.ai, in: Capsule())
                    }
                    Text("\(Format.mark(cardMark)) / \(Format.mark(totalMax))")
                        .font(.maScore(16).monospacedDigit())
                }
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(tint.opacity(0.12), in: Capsule())
            }
        }
    }

    /// What the card has earned so far. Undecided rows contribute the AI's
    /// proposal, exactly as they would if accepted — the chip is a running
    /// total, not a verdict.
    private var cardMark: Double {
        refs.reduce(0) { total, ref in
            guard let result = results.first(where: { $0.questionRef == ref }) else {
                return total
            }
            if result.state == .rejected && !result.markedByHand { return total }
            return total + (result.state == .suggested ? result.aiMark : result.finalMark)
        }
    }

    /// Rows still waiting on the teacher, or on the AI at all.
    private var pendingCount: Int {
        refs.filter { ref in
            guard let result = results.first(where: { $0.questionRef == ref }) else {
                return true
            }
            return result.state == .suggested
        }.count
    }

    private var tint: Color {
        MAInk.score(cardMark, of: totalMax)
    }

    // MARK: Empty

    private var missingAnswer: some View {
        VStack(spacing: 6) {
            Image(systemName: submission.pages.isEmpty ? "doc.questionmark" : "questionmark.folder")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(MAColor.outline)
            Text(submission.pages.isEmpty ? "No page uploaded" : "No page for \(refs.first ?? "this question")")
                .font(.maLabelSM)
                .foregroundStyle(MAColor.onSurfaceVariant)
            if let message = problemMessage {
                Text(message)
                    .font(.maCaption)
                    .foregroundStyle(submission.pages.isEmpty ? MAColor.onSurfaceVariant : MAColor.error)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .background(MAColor.surfaceContainer.opacity(0.35))
    }

    /// Why this card has no answer to show.
    ///
    /// A paper with no pages never reached the app, so it gets a reason to
    /// look for it — not the processing error from a previous attempt, which
    /// would be describing pages that don't exist ("OCR timed out on page 2"
    /// on a paper with no pages is the kind of message that sends a teacher
    /// looking in the wrong place).
    private var problemMessage: String? {
        if submission.pages.isEmpty {
            if let message = submission.errorMessage, !message.isEmpty {
                return message
            }
            return "Refresh from Drive, or upload the PDF again."
        }
        guard submission.status == .failed,
              let message = submission.errorMessage, !message.isEmpty
        else { return nil }
        return message
    }
}

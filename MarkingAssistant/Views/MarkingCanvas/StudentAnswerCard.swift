import SwiftUI

/// One student's answer to the question a section is about: their name as the
/// card's title, the cropped answer underneath, and the mark sitting on it.
///
/// Every student gets a card, including the ones who never uploaded a page or
/// whose page has no answer for this question. A class list with holes in it
/// is how teachers lose track of who still owes work.
struct StudentAnswerCard: View {
    let submission: Submission
    let spec: QuestionSpec
    let page: SubmissionPage?
    let band: CropBand?
    let results: [QuestionResult]
    /// OCR lines for the page — they decide which margin is clear.
    let pageBlocks: [OCRTextBlock]
    /// Highlights on the page that cross this card's crop.
    let bookmarks: [BookmarkRect]
    let flashToken: Int
    /// Set when a sidebar jump landed on one of this card's marks.
    let flashedMarkID: UUID?
    @ObservedObject var controller: CanvasToolController
    var zoom: CGFloat = 1
    let onInkChanged: () -> Void
    let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint) -> Void
    let onWrittenMark: (Double, CGPoint) -> Void
    let onTickInkChanged: ([CGPoint], Set<String>) -> Void
    let onStateChange: () -> Void
    let onRequestDecision: (QuestionResult, CGRect) -> Void
    let onDragCommit: () -> Void
    let onCreateBookmark: (CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    let onMoveBookmark: (BookmarkRect) -> Void
    let onEditNoteBookmark: (BookmarkRect) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(MAColor.hairline)
            if let page, let band {
                AnswerCropView(
                    page: page,
                    band: band,
                    results: results,
                    pageBlocks: pageBlocks,
                    bookmarks: bookmarks,
                    flashMarkID: flashedMarkID,
                    flashToken: flashToken,
                    controller: controller,
                    zoom: zoom,
                    onInkChanged: onInkChanged,
                    onMarkGesture: onMarkGesture,
                    onWrittenMark: onWrittenMark,
                    onTickInkChanged: onTickInkChanged,
                    onStateChange: onStateChange,
                    onRequestDecision: onRequestDecision,
                    onDragCommit: onDragCommit,
                    onCreateBookmark: onCreateBookmark,
                    onDeleteBookmark: onDeleteBookmark,
                    onMoveBookmark: onMoveBookmark,
                    onEditNoteBookmark: onEditNoteBookmark
                )
            } else {
                missingAnswer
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
        .accessibilityIdentifier("answerCard-\(spec.questionRef)-\(submission.studentName)")
    }

    /// Which of this card's marks the feed asked to flash.
    private var header: some View {
        HStack(spacing: 10) {
            Text(submission.studentName)
                .font(.maLabelMD)
                .foregroundStyle(MAColor.onSurface)
                .lineLimit(1)
            Spacer(minLength: 8)
            scoreChip
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var scoreChip: some View {
        if let result = results.first {
            HStack(spacing: 6) {
                if let conflict = result.aiMarkConflict {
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
                    .accessibilityIdentifier("aiConflict-\(spec.questionRef)-\(submission.studentName)")
                }
                HStack(spacing: 5) {
                    if result.state == .suggested {
                        Text("AI")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(MAColor.onPrimary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(MAInk.ai, in: Capsule())
                    }
                    Text(markText(for: result))
                        .font(.maScore(16).monospacedDigit())
                }
                .foregroundStyle(tint(for: result))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(tint(for: result).opacity(0.12), in: Capsule())
            }
        } else {
            Text(page == nil ? "No answer" : "Not marked")
                .font(.maLabelSM)
                .foregroundStyle(MAColor.outline)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MAColor.surfaceContainer, in: Capsule())
        }
    }

    private func markText(for result: QuestionResult) -> String {
        if result.state == .rejected && !result.markedByHand {
            return "– / \(Format.mark(result.maxMark))"
        }
        let value = result.state == .suggested ? result.aiMark : result.finalMark
        return "\(Format.mark(value)) / \(Format.mark(result.maxMark))"
    }

    /// The chip's colour is the mark's own: green for full marks, red for
    /// some, grey for none — never an approval glyph.
    private func tint(for result: QuestionResult) -> Color {
        if result.state == .rejected && !result.markedByHand {
            return MAColor.outline
        }
        let value = result.state == .suggested ? result.aiMark : result.finalMark
        return MAInk.score(value, of: result.maxMark)
    }

    private var missingAnswer: some View {
        VStack(spacing: 6) {
            Image(systemName: submission.pages.isEmpty ? "doc.questionmark" : "questionmark.folder")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(MAColor.outline)
            Text(submission.pages.isEmpty ? "No page uploaded" : "No page for \(spec.questionRef)")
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

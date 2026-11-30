import SwiftUI

extension NormalizedBox {
    /// The box in the page's own 0…1 space, ready for a raw frame.
    var cgRect: CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }
}

/// The question's detected answer area, outlined on the paper. The score box
/// beside it still carries the ref and the number.
///
/// This is the whole-paper half of the review canvas: the teacher reads the
/// student's writing inside its own box instead of hunting a score square in
/// the margin. Display only — the layer never takes a touch, so the Pencil
/// keeps writing and a finger keeps paging exactly as before.
struct AnswerRegionOverlay: View {
    /// One drawn region: where the answer is, and what it was awarded.
    struct Mark: Identifiable, Equatable {
        /// The rubric ref, already in display form.
        let ref: String
        /// The detected answer area, page-normalized (0…1, top-left).
        let box: NormalizedBox
        let verdict: AnswerRegionVerdict
        /// The mark used for the accessibility label: the teacher's number
        /// once decided, the AI's proposal while it is not.
        let value: Double
        let maxValue: Double

        var id: String { ref }
    }

    let marks: [Mark]
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    /// Points to slide everything down when the page is shown through a crop
    /// that does not start at the sheet's top.
    var pageOffsetY: CGFloat = 0

    /// The tint that says at a glance how the question went: green when the
    /// mark showing is the full mark, red when it is not.
    ///
    /// The verdict alone is not enough — an AI suggestion is still
    /// "undecided", yet the teacher needs to see which answers it thinks lost
    /// marks. So the colour follows the number on the paper, whoever set it.
    /// Keeps a region clear of the margin column, where the score boxes and
    /// their tick buttons live. A wash that touches a box reads as if the two
    /// were one control; a gap of a few points is enough to separate them.
    /// Keeps an outline clear of a column on the left.
    ///
    /// The wash must not touch the score boxes, which is why a region stops
    /// short of the column rather than running under it. It keeps a sliver of
    /// room on the other side, though: a paper that starts its answers at the
    /// left edge would otherwise have the first word of every answer cut off.
    static func clampedOffLeft(
        _ box: NormalizedBox,
        marginRight: CGFloat,
        gap: CGFloat = 0.006,
        overflow: CGFloat = 0.02
    ) -> NormalizedBox {
        let limit = marginRight + gap - overflow
        guard limit < box.maxX - 0.02 else { return box }
        guard box.minX < limit else { return box }
        return NormalizedBox(
            x: limit,
            y: box.y,
            w: box.maxX - limit,
            h: box.h
        )
    }

    static func clampedToMargin(
        _ box: NormalizedBox,
        marginLeft: CGFloat,
        gap: CGFloat = 0.006,
        /// How far an answer may reach into the column before it is cut. The
        /// score box is drawn opaque on top, so a sliver underneath is
        /// invisible; cutting there instead chopped the last word off an
        /// answer printed in the paper's right margin.
        overflow: CGFloat = 0.02
    ) -> NormalizedBox {
        let limit = marginLeft - gap + overflow
        guard limit > box.minX + 0.02 else { return box }
        guard box.maxX > limit else { return box }
        return NormalizedBox(
            x: box.x,
            y: box.y,
            w: limit - box.minX,
            h: box.h
        )
    }

    static func tint(value: Double, maxValue: Double) -> Color {
        maxValue > 0 && value >= maxValue - 0.001 ? MAInk.full : MAInk.pen
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Top to bottom, so overlapping regions still read in question
            // order.
            ForEach(marks.sorted { lhs, rhs in
                lhs.box.y == rhs.box.y ? lhs.ref < rhs.ref : lhs.box.y < rhs.box.y
            }) { mark in
                markView(mark)
            }
        }
        .frame(width: pageWidth, height: pageHeight, alignment: .topLeading)
        // Same contract as the badges and the notes: a ghost, never a control.
        .allowsHitTesting(false)
    }

    private func markView(_ mark: Mark) -> some View {
        let tint = Self.tint(value: mark.value, maxValue: mark.maxValue)
        let region = CGRect(
            x: mark.box.x * pageWidth,
            y: mark.box.y * pageHeight + pageOffsetY,
            width: mark.box.w * pageWidth,
            height: mark.box.h * pageHeight
        )
        .insetBy(dx: -1, dy: -1)
        return ZStack(alignment: .topLeading) {
            // The prototype's own weights: a 7% wash you can read the writing
            // through and a crisp 1.7-point edge, so the outline frames the
            // answer instead of tinting it.
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(tint.opacity(0.07))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(tint.opacity(0.75), lineWidth: 1.7)
                }
                .frame(width: region.width, height: region.height)
                .position(x: region.midX, y: region.midY)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Answer region \(QuestionRef.display(mark.ref)), "
                + "\(Format.mark(mark.value)) of \(Format.mark(mark.maxValue))"
        )
        .accessibilityIdentifier("answerRegion-\(QuestionRef.display(mark.ref))")
    }
}

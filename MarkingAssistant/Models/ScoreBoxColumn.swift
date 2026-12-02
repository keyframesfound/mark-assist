import CoreGraphics
import Foundation

/// One implementation of a page's score-box column, shared by the canvas and
/// the flattened PDF.
///
/// These used to be two functions that were meant to agree: the canvas passed
/// the page's OCR lines and merged runs, the exporter passed an empty line list
/// and no merge, so the PDF's squares were larger and its column longer than
/// what the teacher had just looked at. Keeping the maths in one place is what
/// makes the two agree by construction rather than by review.
enum ScoreBoxColumn {

    /// The column as the page draws it: one box per question or merged run.
    struct Layout {
        let boxes: [ScoreBox]
        let groups: [ScoreBoxGroup]
    }

    /// Provisional boxes → merged runs → final column.
    ///
    /// A merged run takes one row, at the first question it covers; its
    /// members no longer reserve rows of their own.
    static func layout(
        results: [QuestionResult],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat,
        margin: ScoreBox.Margin = .right,
        multipleChoiceRefs: Set<String>
    ) -> Layout {
        let provisional = place(
            results: results,
            groups: [],
            blocks: blocks,
            pageAspect: pageAspect,
            margin: margin
        )
        let groups = ScoreBoxMerge.groups(
            results: results,
            boxes: provisional,
            sectionHeadingYs: sectionHeadingYs(blocks),
            multipleChoiceRefs: multipleChoiceRefs
        )
        let merged = Set(groups.flatMap(\.refs))
        let boxes = place(
            results: results.filter { !merged.contains($0.questionRef) },
            groups: groups,
            blocks: blocks,
            pageAspect: pageAspect,
            margin: margin
        )
        return Layout(boxes: boxes, groups: groups)
    }

    /// Allocates one column. The square is sized from the margin the printed
    /// lines leave free, then every box sits as close to its own answer as its
    /// neighbours allow.
    static func place(
        results: [QuestionResult],
        groups: [ScoreBoxGroup],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat,
        margin: ScoreBox.Margin = .right
    ) -> [ScoreBox] {
        let size = ScoreBox.sizeForMargin(
            blocks: blocks,
            margin: margin,
            pageAspect: pageAspect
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
            // fraction, not a point height, so the PDF lands on the same
            // square as the screen.
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
    }

    /// A run never merges across a printed "Section"/"Part" heading.
    static func sectionHeadingYs(_ blocks: [OCRTextBlock]) -> [Double] {
        blocks
            .filter {
                let text = $0.text.lowercased().trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("section") || text.hasPrefix("part")
            }
            .map(\.y)
    }
}

import Foundation

/// Where the columns are on one page, inferred from OCR geometry.
///
/// A worksheet can be one column or two. OCR gives no gutter marker, and a
/// pairwise overlap test fails on a narrow margin label ("1(a)" at x 0.03-0.08)
/// next to indented handwriting (x 0.10-0.45). Instead, find a vertical strip
/// near the middle of the page that almost no OCR line crosses; if one exists,
/// it is the gutter and each block belongs to the side its centre falls on.
/// Blocks wide enough to cross it (headers, tables) belong to neither side and
/// match both.
struct PageColumns {
    let gutter: Double?

    init(ocrBlocks: [OCRTextBlock]) {
        guard ocrBlocks.count >= 6 else { gutter = nil; return }
        gutter = Self.gutter(
            spans: ocrBlocks.map { ($0.x, $0.width) },
            count: ocrBlocks.count
        )
    }

    init(boxes: [NormalizedBox]) {
        guard boxes.count >= 6 else { gutter = nil; return }
        gutter = Self.gutter(
            spans: boxes.map { ($0.x, $0.w) },
            count: boxes.count
        )
    }

    private static func gutter(
        spans: [(x: Double, w: Double)],
        count: Int
    ) -> Double? {
        var best: (x: Double, crossed: Int)?
        for step in 40...60 {
            let x = Double(step) / 100
            var left = 0, right = 0, crossed = 0
            for span in spans {
                if span.x < x && span.x + span.w > x { crossed += 1 }
                else if span.x + span.w <= x { left += 1 }
                else { right += 1 }
            }
            guard left >= 3, right >= 3 else { continue }
            if best == nil || crossed < best!.crossed {
                best = (x, crossed)
            }
        }
        guard let best, best.crossed <= max(2, count / 10) else { return nil }
        return best.x
    }

    /// 0 left, 1 right, nil when the block crosses the gutter.
    func column(of block: OCRTextBlock) -> Int? {
        column(x: block.x, width: block.width)
    }

    func column(of box: NormalizedBox) -> Int? {
        column(x: box.x, width: box.w)
    }

    private func column(x: Double, width: Double) -> Int? {
        guard let gutter else { return 0 }
        if x < gutter && x + width > gutter { return nil }
        return x + width / 2 < gutter ? 0 : 1
    }

    /// With no detected gutter the page is treated as one column. That is the
    /// safe default: a single-column paper can legitimately write its answer
    /// in the right margin, and only a real two-column layout justifies
    /// rejecting a box on the other side of the page.
    func isSameColumn(_ a: OCRTextBlock, _ b: OCRTextBlock) -> Bool {
        guard let ca = column(of: a), let cb = column(of: b) else { return true }
        return ca == cb
    }

    func sharesColumn(_ a: NormalizedBox, _ b: NormalizedBox) -> Bool {
        guard let ca = column(of: a), let cb = column(of: b) else { return true }
        return ca == cb
    }
}

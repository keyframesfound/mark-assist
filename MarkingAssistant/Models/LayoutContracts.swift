import CoreGraphics
import Foundation

// The shared vocabulary of the marking pipeline.
//
// Three stages meet here: grounding (what the page contains), grading (what the
// model says about it) and layout (where marks are drawn). They only agree if
// they agree on coordinates, so every rectangle below is a `NormalizedRect`:
// page fractions in 0…1 with the origin at the TOP-LEFT, which is how the page
// is drawn on screen. Points come from PDFKit, Vision and Gemini; all three are
// converted at the boundary by `PageCoordinateMapper` and never anywhere else.

/// A rectangle in page-normalized coordinates (0…1, top-left origin).
struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    /// A page-normalized box as the region detectors describe it.
    init(_ box: NormalizedBox) {
        self.init(x: box.x, y: box.y, width: box.w, height: box.h)
    }

    var minX: CGFloat { x }
    var maxX: CGFloat { x + width }
    var minY: CGFloat { y }
    var maxY: CGFloat { y + height }
    var midX: CGFloat { x + width * 0.5 }
    var midY: CGFloat { y + height * 0.5 }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    var box: NormalizedBox { NormalizedBox(x: x, y: y, w: width, h: height) }

    func clamped() -> NormalizedRect {
        let cx = min(max(x, 0), 1)
        let cy = min(max(y, 0), 1)
        let cw = min(max(width, 0), 1 - cx)
        let ch = min(max(height, 0), 1 - cy)
        return NormalizedRect(x: cx, y: cy, width: cw, height: ch)
    }

    func union(_ other: NormalizedRect) -> NormalizedRect {
        NormalizedRect(cgRect.union(other.cgRect)).clamped()
    }

    /// Grown by `amount` on every side, then clamped to the page.
    func expanded(by amount: CGFloat) -> NormalizedRect {
        NormalizedRect(
            x: x - amount,
            y: y - amount,
            width: width + amount * 2,
            height: height + amount * 2
        ).clamped()
    }

    func inset(by amount: CGFloat) -> NormalizedRect {
        NormalizedRect(
            x: x + amount,
            y: y + amount,
            width: max(width - amount * 2, 0),
            height: max(height - amount * 2, 0)
        ).clamped()
    }

    func intersects(_ other: NormalizedRect) -> Bool {
        cgRect.intersects(other.cgRect)
    }

    func intersectionArea(_ other: NormalizedRect) -> CGFloat {
        let intersection = cgRect.intersection(other.cgRect)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }

    func contains(_ point: CGPoint) -> Bool {
        x <= point.x && point.x <= maxX && y <= point.y && point.y <= maxY
    }

    var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// Distance between the two centres, in page fractions.
    func distance(to other: NormalizedRect) -> CGFloat {
        hypot(other.midX - midX, other.midY - midY)
    }
}

/// One coherent piece of student writing the page was cut into.
///
/// The ID is the model's handle for the region: it writes `["B7", "B8"]` and
/// the layout resolves those strings back to pixels. A grading response can
/// therefore never invent a rectangle — only name a block that already exists.
struct GroundedBlock: Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let pageIndex: Int
    let rect: NormalizedRect
    let readingOrderIndex: Int
    /// Share of the block's cells that hold student ink (0…1).
    let inkDensity: Float
}

/// Where a question is printed on the blank paper, in canonical order.
struct QuestionAnchor: Equatable, Hashable, Sendable, Identifiable {
    let questionID: String
    /// 0-based order down the paper: `1(a) < 1(b) < 2`.
    let canonicalIndex: Int
    let pageIndex: Int
    let anchorRect: NormalizedRect

    var id: String { questionID }
}

/// A page's ink, reduced to two small rasters.
///
/// Full-page bitmaps are 12 MB and an iPad runs out of memory holding a class.
/// These two grids are the whole memory cost of grounding: 48 KB for edge
/// snapping, 3 KB for note placement, and both are page fractions already so no
/// coordinate maths is needed to read them.
struct InkMaskGrid: Equatable, Sendable {
    let pageIndex: Int

    /// Width of `inkMask` / `printedMask` in cells.
    var maskWidth: Int
    /// Height of `inkMask` / `printedMask` in cells.
    var maskHeight: Int
    /// 1 where this pixel is student ink the blank paper does not have.
    var inkMask: [UInt8]
    /// 1 where the blank paper has printed ink.
    var printedMask: [UInt8]

    /// Width of the coarse occupancy grids in cells.
    var occupancyCols: Int
    /// Height of the coarse occupancy grids in cells.
    var occupancyRows: Int
    /// Student ink, coarsely: 1 where a cell holds any writing.
    var occupancyInk: [UInt8]
    /// Printed ink, coarsely.
    var occupancyPrinted: [UInt8]

    static let maskWidth = 192
    static let maskHeight = 256
    static let occupancyCols = 48
    static let occupancyRows = 64

    init(
        pageIndex: Int,
        maskWidth: Int = InkMaskGrid.maskWidth,
        maskHeight: Int = InkMaskGrid.maskHeight,
        inkMask: [UInt8],
        printedMask: [UInt8],
        occupancyCols: Int = InkMaskGrid.occupancyCols,
        occupancyRows: Int = InkMaskGrid.occupancyRows,
        occupancyInk: [UInt8],
        occupancyPrinted: [UInt8]
    ) {
        self.pageIndex = pageIndex
        self.maskWidth = maskWidth
        self.maskHeight = maskHeight
        self.inkMask = inkMask
        self.printedMask = printedMask
        self.occupancyCols = occupancyCols
        self.occupancyRows = occupancyRows
        self.occupancyInk = occupancyInk
        self.occupancyPrinted = occupancyPrinted
    }

    /// An empty page — the shape every consumer must survive.
    static func blank(pageIndex: Int) -> InkMaskGrid {
        InkMaskGrid(
            pageIndex: pageIndex,
            inkMask: Array(repeating: 0, count: maskWidth * maskHeight),
            printedMask: Array(repeating: 0, count: maskWidth * maskHeight),
            occupancyInk: Array(repeating: 0, count: occupancyCols * occupancyRows),
            occupancyPrinted: Array(repeating: 0, count: occupancyCols * occupancyRows)
        )
    }

    func ink(row: Int, column: Int) -> Bool {
        guard row >= 0, row < maskHeight, column >= 0, column < maskWidth else { return false }
        return inkMask[row * maskWidth + column] != 0
    }

    func occupancy(row: Int, column: Int) -> Bool {
        guard row >= 0, row < occupancyRows, column >= 0, column < occupancyCols else { return false }
        return occupancyInk[row * occupancyCols + column] != 0
    }

    func printedOccupancy(row: Int, column: Int) -> Bool {
        guard row >= 0, row < occupancyRows, column >= 0, column < occupancyCols else { return false }
        return occupancyPrinted[row * occupancyCols + column] != 0
    }

    /// Every ink pixel inside `rect`, as one normalised box. Nil when the
    /// search finds nothing.
    ///
    /// The search is deliberately confined to the rectangle it was given: a
    /// highlight may grow to include a descender or a crossed `t`, but it can
    /// never jump into the next question.
    func inkBounds(in rect: NormalizedRect) -> NormalizedRect? {
        let area = rect.clamped()
        let c0 = max(Int((area.minX * CGFloat(maskWidth)).rounded(.down)), 0)
        let c1 = min(Int((area.maxX * CGFloat(maskWidth)).rounded(.up)), maskWidth)
        let r0 = max(Int((area.minY * CGFloat(maskHeight)).rounded(.down)), 0)
        let r1 = min(Int((area.maxY * CGFloat(maskHeight)).rounded(.up)), maskHeight)
        guard c0 < c1, r0 < r1 else { return nil }

        var minColumn = c1
        var maxColumn = c0
        var minRow = r1
        var maxRow = r0
        for row in r0..<r1 {
            for column in c0..<c1 where inkMask[row * maskWidth + column] != 0 {
                minColumn = min(minColumn, column)
                maxColumn = max(maxColumn, column)
                minRow = min(minRow, row)
                maxRow = max(maxRow, row)
            }
        }
        guard minColumn <= maxColumn, minRow <= maxRow else { return nil }
        return NormalizedRect(
            x: CGFloat(minColumn) / CGFloat(maskWidth),
            y: CGFloat(minRow) / CGFloat(maskHeight),
            width: CGFloat(maxColumn - minColumn + 1) / CGFloat(maskWidth),
            height: CGFloat(maxRow - minRow + 1) / CGFloat(maskHeight)
        )
    }

    /// Share of `rect` covered by student ink (0…1).
    func inkFraction(in rect: NormalizedRect) -> CGFloat {
        let area = rect.clamped()
        let c0 = max(Int((area.minX * CGFloat(maskWidth)).rounded(.down)), 0)
        let c1 = min(Int((area.maxX * CGFloat(maskWidth)).rounded(.up)), maskWidth)
        let r0 = max(Int((area.minY * CGFloat(maskHeight)).rounded(.down)), 0)
        let r1 = min(Int((area.maxY * CGFloat(maskHeight)).rounded(.up)), maskHeight)
        guard c0 < c1, r0 < r1 else { return 0 }
        var inked = 0
        for row in r0..<r1 {
            for column in c0..<c1 where inkMask[row * maskWidth + column] != 0 {
                inked += 1
            }
        }
        return CGFloat(inked) / CGFloat((c1 - c0) * (r1 - r0))
    }

    func block(id: String, rect: NormalizedRect, order: Int) -> GroundedBlock {
        GroundedBlock(
            id: id,
            pageIndex: pageIndex,
            rect: rect.clamped(),
            readingOrderIndex: order,
            inkDensity: Float(inkFraction(in: rect))
        )
    }
}

// MARK: - What the model is allowed to say

enum GradingVerdict: String, Codable, Equatable, Sendable {
    case correct
    case partial
    case incorrect
    case unanswered
}

/// The one response shape both providers must produce.
///
/// Note what is absent: coordinates. The model names blocks; the page owns the
/// geometry. That is the whole point — a vision model reading a dense paper is
/// good at "this is wrong" and unreliable at "it is at (0.31, 0.62)".
struct AIGradingResult: Codable, Equatable, Sendable {
    var questions: [GradedQuestion]
}

struct GradedQuestion: Codable, Equatable, Sendable, Identifiable {
    var questionID: String
    var awardedMarks: Double
    var maxMarks: Double
    var verdict: GradingVerdict
    var evidenceBlockIDs: [String]
    var highlights: [GradedHighlight]

    var id: String { questionID }

    enum CodingKeys: String, CodingKey {
        case questionID = "question_id"
        case awardedMarks = "awarded_marks"
        case maxMarks = "max_marks"
        case verdict
        case evidenceBlockIDs = "evidence_block_ids"
        case highlights
    }

    init(
        questionID: String,
        awardedMarks: Double,
        maxMarks: Double,
        verdict: GradingVerdict,
        evidenceBlockIDs: [String],
        highlights: [GradedHighlight] = []
    ) {
        self.questionID = questionID
        self.awardedMarks = awardedMarks
        self.maxMarks = maxMarks
        self.verdict = verdict
        self.evidenceBlockIDs = evidenceBlockIDs
        self.highlights = highlights
    }
}

struct GradedHighlight: Codable, Equatable, Sendable {
    var verdict: GradingVerdict
    var evidenceBlockIDs: [String]
    var note: String?

    enum CodingKeys: String, CodingKey {
        case verdict
        case evidenceBlockIDs = "evidence_block_ids"
        case note
    }
}

// MARK: - What the page actually draws

/// The finished geometry for one page: highlights placed, score boxes ordered,
/// notes seated. Both the canvas and the PDF exporter draw from this value and
/// nothing else, which is what makes screen and paper match.
struct ResolvedPageLayout: Equatable, Sendable {
    var pageIndex: Int
    var highlights: [ResolvedHighlight]
    var scoreBoxes: [ResolvedScoreBox]
    var notes: [ResolvedAINote]

    static func empty(pageIndex: Int) -> ResolvedPageLayout {
        ResolvedPageLayout(pageIndex: pageIndex, highlights: [], scoreBoxes: [], notes: [])
    }
}

struct ResolvedHighlight: Equatable, Sendable, Identifiable {
    let id: String
    let questionID: String
    let verdict: GradingVerdict
    let rect: NormalizedRect
}

struct ResolvedScoreBox: Equatable, Sendable, Identifiable {
    let id: String
    let questionID: String
    let canonicalIndex: Int
    let awardedMarks: Double
    let maxMarks: Double
    let rect: NormalizedRect
    /// The point on the student's answer the box belongs to, when it sits far
    /// enough away to need a connector.
    let anchorPoint: CGPoint?
    let needsConnector: Bool
}

struct ResolvedAINote: Equatable, Sendable, Identifiable {
    let id: String
    let questionID: String
    let text: String
    let verdict: GradingVerdict
    let rect: NormalizedRect
    let targetHighlightRect: NormalizedRect
    let leaderStart: CGPoint?
    let leaderEnd: CGPoint?
}

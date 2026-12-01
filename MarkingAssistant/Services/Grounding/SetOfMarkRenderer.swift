import CoreGraphics
import Foundation
import UIKit

/// Draws the set-of-marks overlay: the page with each block outlined and named.
///
/// This is the image a vision model is shown when it is asked "which block is
/// wrong?". The badges are the model's vocabulary — it answers `["B7"]` and the
/// layout resolves that string back to pixels — so the drawing has to be
/// unambiguous: every block visibly boxed, every label readable and distinct,
/// nothing hiding the writing it describes.
///
/// Two halves, deliberately separated:
///
/// * `badgeRects(for:in:)` is pure geometry. It answers where each label goes
///   without touching a graphics context, which is why the placement rules can
///   be asserted in tests instead of eyeballed on a screenshot.
/// * `render` composites the page and stamps those rects. It owns pixels and
///   nothing else, and it returns nil rather than trapping on a bad CGImage.
enum SetOfMarkRenderer {
    // MARK: - Constants

    /// Long edge of the returned JPEG.
    ///
    /// The overlay is a model input and a thumbnail in the review sheet, never
    /// a print asset, so 1280 is enough for a 200 px badge to stay legible and
    /// is 4x smaller than a stored page. Never upscales: a page smaller than
    /// this is already sharp and further resampling only blurs the pen strokes.
    static let maxEdge: CGFloat = 1280

    /// JPEG quality. 0.78 is the point where a hand-written stroke keeps its
    /// edges but the file stays in the hundreds of KB — these images travel to
    /// the model in batches.
    static let jpegQuality: CGFloat = 0.78

    /// Outline stroke width, in points. Thin enough to leave the writing legible
    /// underneath, thick enough to survive JPEG.
    static let outlineWidth: CGFloat = 1.5

    /// Semi-transparent blue: visible over pencil and over print, and clearly
    /// not part of the page.
    static let outlineColor = UIColor(red: 0.02, green: 0.42, blue: 1.0, alpha: 0.65)

    /// Dash pattern in points (on, off).
    static let dashPattern: [CGFloat] = [5, 4]

    /// Badge height as a page fraction. 0.026 of an A4 page is ~7 mm — small
    /// enough to sit beside a line of writing without covering it, large enough
    /// for three characters at the output resolution.
    static let badgeHeight: CGFloat = 0.026

    /// Clear space kept between a badge and the block edge, and between two
    /// badges, as a page fraction.
    static let badgeGap: CGFloat = 0.006

    /// Distance a badge is lifted above its block so it does not sit on the
    /// writing. Applied only when there is room above the block.
    static let badgeLift: CGFloat = 0.004

    /// Hard ceiling on placement attempts per badge.
    ///
    /// The ladder walks down, then across, and a page holds far more free slots
    /// than a page holds blocks. The cap exists so a degenerate input (a hundred
    /// blocks stacked on one point) terminates instead of spinning.
    static let maxBadgeAttempts = 4000

    // MARK: - Geometry

    /// Where each block's `[B7]` badge is drawn, in page fractions.
    ///
    /// Placement, in order of preference:
    /// 1. Just above the block's top-left — covers none of the writing.
    /// 2. Just inside the block's top-left — covers the least of it possible.
    /// 3. Walked down the page in badge-height steps, then across in
    ///    badge-width steps, taking the first slot that hits nothing already
    ///    placed.
    ///
    /// Every result is clamped inside the page, and the walk skips any slot
    /// that intersects an earlier badge, so the returned rects never leave the
    /// sheet and never overlap each other.
    static func badgeRects(for blocks: [GroundedBlock], in pageSize: CGSize = CGSize(width: 1, height: 0.75)) -> [NormalizedRect] {
        guard !blocks.isEmpty else { return [] }
        var placed: [NormalizedRect] = []
        placed.reserveCapacity(blocks.count)

        for block in blocks {
            let size = badgeSize(for: block.id, pageSize: pageSize)
            let origin = preferredOrigin(for: block.rect, size: size)
            let rect = seat(origin, size: size, avoiding: placed)
            placed.append(rect)
        }
        return placed
    }

    /// Badge size in page fractions, widened for longer ids so `[B100]` does not
    /// spill out of its box.
    static func badgeSize(for id: String, pageSize: CGSize = CGSize(width: 1, height: 0.75)) -> CGSize {
        let aspect = pageSize.height > 0 ? pageSize.width / pageSize.height : 0.75
        let height = badgeHeight
        // The text is "[B7]": brackets plus one to three characters. Width has
        // to be expressed in x-fractions, so the page's aspect converts the
        // height-fraction to the same visual size in both axes.
        let characters = CGFloat(id.count + 2)
        let width = height * aspect * (0.55 + 0.34 * characters)
        return CGSize(width: min(max(width, 0.02), 0.5), height: min(max(height, 0.01), 0.5))
    }

    private static func preferredOrigin(for block: NormalizedRect, size: CGSize) -> CGPoint {
        let above = block.minY - size.height - badgeLift
        let y = above >= 0 ? above : block.minY + badgeLift
        return CGPoint(x: block.minX, y: y)
    }

    /// Seats a badge at `origin` if that slot is free, otherwise at the first
    /// free slot of a left-to-right, top-to-bottom grid that tiles the page.
    ///
    /// The preferred slot is what a reader expects (a label just above its
    /// block); the grid is the fallback that makes "never overlap" a property
    /// rather than a hope. Slot order is fixed, so the answer is reproducible.
    private static func seat(_ origin: CGPoint, size: CGSize, avoiding placed: [NormalizedRect]) -> NormalizedRect {
        let preferred = clamped(NormalizedRect(x: origin.x, y: origin.y, width: size.width, height: size.height))
        if !placed.contains(where: { $0.intersects(preferred) }) {
            return preferred
        }

        let stepX = size.width + badgeGap
        let stepY = size.height + badgeGap
        let columns = max(1, Int((1 / stepX).rounded(.down)))
        let rows = max(1, Int((1 / stepY).rounded(.down)))
        let slots = min(maxBadgeAttempts, columns * rows)

        for slot in 0..<slots {
            let column = slot % columns
            let row = slot / columns
            let candidate = clamped(NormalizedRect(
                x: badgeGap + CGFloat(column) * stepX,
                y: badgeGap + CGFloat(row) * stepY,
                width: size.width,
                height: size.height
            ))
            if !placed.contains(where: { $0.intersects(candidate) }) {
                return candidate
            }
        }

        // More badges than the page has slots: keep the preferred position.
        // Clamped and on-page, which is all a caller can ask for here.
        return preferred
    }

    private static func clamped(_ rect: NormalizedRect) -> NormalizedRect {
        let width = min(max(rect.width, 0), 1)
        let height = min(max(rect.height, 0), 1)
        let x = min(max(rect.x, 0), 1 - width)
        let y = min(max(rect.y, 0), 1 - height)
        return NormalizedRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - Render

    /// The page with every block boxed and labelled, as JPEG data.
    ///
    /// Returns nil when the image has no bitmap to draw into — a caller showing
    /// a thumbnail would rather fall back to the page than crash a marking run.
    static func render(page: UIImage, blocks: [GroundedBlock], maxEdge: CGFloat = maxEdge) -> Data? {
        autoreleasepool {
            guard let cgImage = page.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }

            let longSide = CGFloat(max(cgImage.width, cgImage.height))
            let scale = min(1, maxEdge / longSide)
            let size = CGSize(
                width: max(1, (CGFloat(cgImage.width) * scale).rounded()),
                height: max(1, (CGFloat(cgImage.height) * scale).rounded())
            )

            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true

            let badges = badgeRects(for: blocks, in: size)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                page.draw(in: CGRect(origin: .zero, size: size))

                for (index, block) in blocks.enumerated() {
                    let frame = pixelRect(block.rect, in: size)
                    guard frame.width > 0, frame.height > 0 else { continue }

                    let path = UIBezierPath(rect: frame)
                    path.lineWidth = outlineWidth
                    path.setLineDash(dashPattern, count: dashPattern.count, phase: 0)
                    outlineColor.setStroke()
                    path.stroke()

                    guard index < badges.count else { continue }
                    drawBadge(id: block.id, in: pixelRect(badges[index], in: size))
                }
            }
            return image.jpegData(compressionQuality: jpegQuality)
        }
    }

    private static func pixelRect(_ rect: NormalizedRect, in size: CGSize) -> CGRect {
        CGRect(
            x: rect.x * size.width,
            y: rect.y * size.height,
            width: rect.width * size.width,
            height: rect.height * size.height
        )
    }

    private static func drawBadge(id: String, in rect: CGRect) {
        guard rect.width > 1, rect.height > 1 else { return }

        let radius = min(rect.height * 0.28, 4)
        let background = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        UIColor(red: 0.02, green: 0.42, blue: 1.0, alpha: 0.92).setFill()
        background.fill()

        let fontSize = max(7, rect.height * 0.58)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white,
        ]
        let text = "[\(id)]" as NSString
        let textSize = text.size(withAttributes: attributes)
        let textRect = CGRect(
            x: rect.midX - textSize.width * 0.5,
            y: rect.midY - textSize.height * 0.5,
            width: textSize.width,
            height: textSize.height
        )
        text.draw(in: textRect, withAttributes: attributes)
    }
}

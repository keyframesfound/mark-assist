import CoreGraphics
import Foundation

/// Cuts a page's ink mask into the blocks the model names.
///
/// The mask is 192x256 of one-bit "the student wrote here". Characters on one
/// line are a handful of disconnected specks; the question is which specks
/// belong to the same sentence. That is a purely geometric judgement, and it is
/// made here rather than by a vision model because it has to be explainable and
/// repeatable: the same page must produce `B1`…`B9` in the same order on every
/// run, or the grader's evidence and the screen's highlights stop agreeing.
///
/// Coordinates come out as page fractions, and the block's density is measured
/// on the original mask — not the closed one — so a block that spans wide
/// spaces reports a low density honestly.
enum InkBlockClusterer {
    // MARK: - Constants

    /// Horizontal closing kernel, in mask cells.
    ///
    /// 5 cells at 192 across an A4 page is ~2.4 mm — wider than the gap between
    /// letters and narrower than the gap between two answers written side by
    /// side. Anything larger starts welding a question to its answer; anything
    /// smaller leaves a letter per component.
    static let closingKernel = 5

    /// Smallest component worth keeping, in ink cells.
    ///
    /// A full stop at this resolution is 2–4 cells. Six removes scanner flecks,
    /// dust and the dot of an `i` that got separated from its stem, while the
    /// closing pass has already merged anything that belongs to a run of text.
    static let minComponentCells = 6

    /// The outer band every stage agrees to ignore.
    static let marginFraction: CGFloat = 0.015

    /// Share of the shorter block's height two blocks must overlap to sit on
    /// the same line.
    ///
    /// Half is the visual test a reader applies: two boxes overlapping by less
    /// than half their height read as stacked (a question above an answer), not
    /// as one line.
    static let verticalOverlapRatio: CGFloat = 0.5

    /// Largest horizontal gap, as a page fraction, that still reads as one line.
    ///
    /// 0.04 of 192 cells is ~7.7 cells — a word space and a little more. It
    /// catches a gap the 5-cell closing could not bridge without swallowing a
    /// genuinely separate column of working.
    static let maxHorizontalGap: CGFloat = 0.04

    /// A block joins the current reading band when its mid-line is this close
    /// to the band's, as a multiple of the median block height.
    ///
    /// 0.5 of a median line is the point at which two lines stop looking
    /// side-by-side and start looking stacked.
    static let bandFraction: CGFloat = 0.5

    // MARK: - Entry point

    /// Reading-ordered blocks for one page.
    ///
    /// Deterministic by construction: the raster is scanned row-major, unions
    /// are resolved to the lowest index, and every sort has an explicit
    /// tie-break. Running this twice on the same grid returns the same array.
    static func cluster(pageIndex: Int, ink: InkMaskGrid) -> [GroundedBlock] {
        let width = ink.maskWidth
        let height = ink.maskHeight
        guard width > 0, height > 0, ink.inkMask.count >= width * height else { return [] }

        let closed = closeHorizontally(ink.inkMask, width: width, height: height, kernel: closingKernel)
        let components = connectedComponents(closed, width: width, height: height)
        guard !components.isEmpty else { return [] }

        let merged = merge(components, width: width, height: height)
        guard !merged.isEmpty else { return [] }

        let ordered = readingOrder(merged)

        return ordered.enumerated().map { offset, box in
            let rect = NormalizedRect(
                x: CGFloat(box.minC) / CGFloat(width),
                y: CGFloat(box.minR) / CGFloat(height),
                width: CGFloat(box.maxC - box.minC + 1) / CGFloat(width),
                height: CGFloat(box.maxR - box.minR + 1) / CGFloat(height)
            )
            return GroundedBlock(
                id: "B\(offset + 1)",
                pageIndex: pageIndex,
                rect: rect,
                readingOrderIndex: offset,
                inkDensity: Float(ink.inkFraction(in: rect))
            )
        }
    }

    // MARK: - Morphology

    /// Horizontal closing: dilate then erode along each row, so characters on a
    /// line fuse while nothing grows permanently in height.
    static func closeHorizontally(_ mask: [UInt8], width: Int, height: Int, kernel: Int) -> [UInt8] {
        let half = max(kernel, 1) / 2
        guard half > 0, width > 0, height > 0, mask.count >= width * height else { return mask }

        var grown = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                let low = max(0, x - half)
                let high = min(width - 1, x + half)
                for k in low...high { grown[row + k] = 1 }
            }
        }

        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let low = max(0, x - half)
                let high = min(width - 1, x + half)
                // A clipped window is not a full window: erosion at the frame
                // edge has no information, so it does not write ink there.
                guard high - low == 2 * half else { continue }
                var full = true
                for k in low...high where grown[row + k] == 0 {
                    full = false
                    break
                }
                if full { out[row + x] = 1 }
            }
        }

        // Erosion trims half the kernel off the end of every run, so a closed
        // line would come back two cells shorter on each side than the ink it
        // describes. Union with the input keeps the box honest: closing may
        // only ever add pixels, never move an edge inward.
        for i in 0..<(width * height) where mask[i] != 0 {
            out[i] = 1
        }
        return out
    }

    // MARK: - Components

    /// One connected run of ink and the box that contains it.
    struct Component: Equatable {
        var minC: Int
        var maxC: Int
        var minR: Int
        var maxR: Int
        var cells: Int

        var midY: CGFloat { (CGFloat(minR) + CGFloat(maxR)) * 0.5 }
        var height: Int { maxR - minR + 1 }
    }

    /// 8-connected component labelling by explicit stack.
    ///
    /// 8-connected because a hand-written stroke is diagonal as often as not;
    /// 4-connectivity splits every `v` into two pieces.
    static func connectedComponents(_ mask: [UInt8], width: Int, height: Int) -> [Component] {
        guard width > 0, height > 0, mask.count >= width * height else { return [] }
        let work = mask
        var visited = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        var result: [Component] = []

        let marginCols = max(1, Int((CGFloat(width) * marginFraction).rounded(.up)))
        let marginRows = max(1, Int((CGFloat(height) * marginFraction).rounded(.up)))

        for start in 0..<(width * height) {
            guard work[start] != 0, !visited[start] else { continue }
            visited[start] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)

            var component = Component(
                minC: start % width,
                maxC: start % width,
                minR: start / width,
                maxR: start / width,
                cells: 0
            )
            while let index = stack.popLast() {
                let y = index / width
                let x = index % width
                component.cells += 1
                component.minC = min(component.minC, x)
                component.maxC = max(component.maxC, x)
                component.minR = min(component.minR, y)
                component.maxR = max(component.maxR, y)

                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < height else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < width else { continue }
                        let next = ny * width + nx
                        if work[next] != 0, !visited[next] {
                            visited[next] = true
                            stack.append(next)
                        }
                    }
                }
            }

            guard component.cells >= minComponentCells else { continue }
            // A component living entirely inside the frame margin is a scan
            // edge or a crop guide, never writing.
            let whollyInMargin =
                component.maxC < marginCols
                || component.minC >= width - marginCols
                || component.maxR < marginRows
                || component.minR >= height - marginRows
            if whollyInMargin { continue }
            result.append(component)
        }
        return result
    }

    // MARK: - Merging

    /// Joins components that sit on the same line with only a word gap between
    /// them.
    static func merge(_ components: [Component], width: Int, height: Int) -> [Component] {
        guard components.count > 1 else { return components }

        var parent = Array(0..<components.count)
        func root(_ start: Int) -> Int {
            var index = start
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }

        for i in 0..<components.count {
            for j in (i + 1)..<components.count {
                guard sharesLine(components[i], components[j], width: width) else { continue }
                let a = root(i)
                let b = root(j)
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }

        // Merge in first-occurrence order so the output order never depends on
        // a hash or a dictionary traversal.
        var merged: [Int: Component] = [:]
        var order: [Int] = []
        for index in 0..<components.count {
            let key = root(index)
            if var box = merged[key] {
                box.minC = min(box.minC, components[index].minC)
                box.maxC = max(box.maxC, components[index].maxC)
                box.minR = min(box.minR, components[index].minR)
                box.maxR = max(box.maxR, components[index].maxR)
                box.cells += components[index].cells
                merged[key] = box
            } else {
                merged[key] = components[index]
                order.append(key)
            }
        }
        return order.compactMap { merged[$0] }
    }

    /// True when the pair sits on one line and the only thing between them is a
    /// gap no wider than `maxHorizontalGap`.
    static func sharesLine(_ a: Component, _ b: Component, width: Int) -> Bool {
        let overlap = min(a.maxR, b.maxR) - max(a.minR, b.minR) + 1
        guard overlap > 0 else { return false }
        let shorter = min(a.height, b.height)
        guard shorter > 0, CGFloat(overlap) / CGFloat(shorter) >= verticalOverlapRatio else { return false }

        let gap: Int
        if a.minC > b.maxC {
            gap = a.minC - b.maxC - 1
        } else if b.minC > a.maxC {
            gap = b.minC - a.maxC - 1
        } else {
            gap = 0
        }
        guard width > 0 else { return gap <= 0 }
        return CGFloat(max(0, gap)) / CGFloat(width) <= maxHorizontalGap
    }

    // MARK: - Reading order

    /// Sorts into bands top-to-bottom, then left-to-right inside a band.
    ///
    /// A band is a run of blocks whose mid-lines sit within half a median block
    /// height of each other. That tolerance is what keeps a superscript or a
    /// short answer beside a long one from being read as a different paragraph.
    static func readingOrder(_ boxes: [Component]) -> [Component] {
        guard boxes.count > 1 else { return boxes }

        let heights = boxes.map { $0.height }.sorted()
        let medianHeight = CGFloat(heights[heights.count / 2])
        let tolerance = max(1, bandFraction * medianHeight)

        let sorted = boxes.enumerated().sorted { lhs, rhs in
            if lhs.element.midY != rhs.element.midY { return lhs.element.midY < rhs.element.midY }
            if lhs.element.minC != rhs.element.minC { return lhs.element.minC < rhs.element.minC }
            return lhs.offset < rhs.offset
        }.map { $0.element }

        var bands: [[Component]] = []
        var bandMidY: [CGFloat] = []

        for box in sorted {
            if let last = bands.indices.last, abs(box.midY - bandMidY[last]) < tolerance {
                bands[last].append(box)
                let count = CGFloat(bands[last].count)
                bandMidY[last] = (bandMidY[last] * (count - 1) + box.midY) / count
            } else {
                bands.append([box])
                bandMidY.append(box.midY)
            }
        }

        return bands.flatMap { band in
            band.sorted { lhs, rhs in
                if lhs.minC != rhs.minC { return lhs.minC < rhs.minC }
                if lhs.minR != rhs.minR { return lhs.minR < rhs.minR }
                return lhs.maxC < rhs.maxC
            }
        }
    }
}

import CoreGraphics
import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// Turns a photographed page into the two small rasters the rest of grounding
/// works on: 192x256 "this pixel is student ink" and 48x64 "this cell has
/// something on it".
///
/// The whole point is memory. A stored page is 1600 px on the long edge — 12 MB
/// decoded — and an iPad holding a class of sixty would be killed long before
/// the last paper. Everything here runs on a 512 px working buffer (262 KB),
/// and the only values that survive the call are the two grids (51 KB total).
///
/// Two paths, one contract:
///
/// * With a blank template, the printed page is subtracted, so what remains is
///   only what the student added. This is the honest path — the marks the model
///   reasons about are handwriting, not question text.
/// * Without one, the page is adaptively thresholded and thin scan-edge debris
///   is dropped. There is no way to tell print from pen in that case, so
///   `printedMask` stays empty and `inkMask` carries everything.
///
/// There is no caching and no shared state: `build` is a pure function of the
/// two images, which is what lets the diff-grader compare two runs of the same
/// paper and get the same mask.
enum InkMaskBuilder {
    // MARK: - Constants

    /// Long edge of the grayscale working buffer.
    ///
    /// 512 px across an A4 page is ~0.35 mm per pixel — a light pencil line is
    /// still several pixels wide after the drop from 1600, and the buffer is
    /// 700x smaller than the source. The grid that survives is 192x256, so
    /// anything above 512 here buys nothing downstream.
    static let workingMaxEdge = 512

    /// How much darker the blank paper is than the student page before a pixel
    /// counts as added ink, on the 0…255 luminance scale.
    ///
    /// Paper texture, JPEG ringing and a pen that barely scratches the surface
    /// all move a pixel by a few levels; real handwriting moves it by 60+. 28
    /// keeps faint pencil without turning scanner noise into a "block".
    static let inkThreshold = 28

    /// Template luminance below which a pixel is "printed".
    ///
    /// Printed glyph cores sit under 60; 140 takes in the anti-aliased edge of
    /// a glyph without reaching the lightly-ruled lines on most paper. The
    /// resulting mask is dilated before subtraction, so a page whose blank
    /// template is off by a pixel does not leave a grey ghost of every question.
    static let templateDarkThreshold: UInt8 = 140

    /// Largest translation searched when aligning the template to the page.
    ///
    /// The two images are shot separately — a re-scan or a second exposure
    /// moves the sheet by a few millimetres, which is ~8 px at 512. Beyond
    /// that the page is probably rotated and subtraction is the wrong tool.
    static let alignmentRadius = 8

    /// Sample every N pixels when scoring an alignment shift.
    ///
    /// 289 shifts over 512² is 75M additions; stepping by two quarters that and
    /// changes the winning shift only when two shifts are within noise of each
    /// other. The subtraction itself is still done at full resolution.
    static let alignmentSampleStep = 2

    /// Side of the local window used by the adaptive threshold, in pixels.
    ///
    /// 15 px at 512 covers ~5 mm of paper — wider than a glyph, so the mean is
    /// the local paper brightness and not the stroke being tested.
    static let adaptiveWindow = 15

    /// How far below the local mean a pixel must fall to be ink.
    ///
    /// The mean sits on the paper side of the histogram; subtracting 12 moves
    /// the cut just under it, which catches pencil without catching paper
    /// shadow from a phone held at an angle.
    static let adaptiveBias = 12

    /// Fraction of the page treated as the outer margin.
    ///
    /// Scanners and phone cameras leave a dark edge, and every "component
    /// touching the frame" filter in this pipeline uses the same 1.5%.
    static let marginFraction: CGFloat = 0.015

    // MARK: - Public entry point

    #if canImport(UIKit)
    /// Builds the two-grid summary of one student page.
    ///
    /// - Parameters:
    ///   - page: the student's page, upright.
    ///   - pageIndex: stored on the grid so downstream values carry it.
    ///   - blank: the same page before the student wrote on it. When nil the
    ///     adaptive-threshold path runs and `printedMask` is empty.
    static func build(page: UIImage, pageIndex: Int, blank: UIImage?) -> InkMaskGrid {
        autoreleasepool {
            guard let student = grayscale(page, maxEdge: workingMaxEdge) else {
                return InkMaskGrid.blank(pageIndex: pageIndex)
            }

            var inkFull: [UInt8] = []
            var printedFull: [UInt8]?

            if let blank,
               let blankImage = blank.cgImage,
               let template = grayscale(blankImage, width: student.width, height: student.height) {
                // Align first: the template was shot separately, so a global
                // shift of a few pixels would otherwise be read as ink on every
                // printed line.
                let shift = alignmentShift(
                    template: template.pixels,
                    student: student.pixels,
                    width: student.width,
                    height: student.height
                )
                let moved = shifted(
                    template.pixels,
                    dx: shift.dx,
                    dy: shift.dy,
                    width: student.width,
                    height: student.height
                )
                inkFull = subtract(template: moved, student: student.pixels, width: student.width)
                printedFull = darkMask(moved, width: student.width, height: student.height)
            } else {
                inkFull = adaptiveInk(student.pixels, width: student.width, height: student.height)
            }

            let w = InkMaskGrid.maskWidth
            let h = InkMaskGrid.maskHeight
            var inkMask = downsample(
                inkFull,
                srcWidth: student.width,
                srcHeight: student.height,
                toWidth: w,
                toHeight: h
            )

            // The template path has already excluded print; the adaptive path
            // has not, so its scan-edge debris is dropped here, on the small
            // grid where the walk costs 49k cells instead of 262k.
            if printedFull == nil {
                removeMarginComponents(&inkMask, width: w, height: h)
            }

            let printedMask: [UInt8]
            if let printedFull {
                printedMask = downsample(
                    printedFull,
                    srcWidth: student.width,
                    srcHeight: student.height,
                    toWidth: w,
                    toHeight: h
                )
            } else {
                printedMask = [UInt8](repeating: 0, count: w * h)
            }

            return InkMaskGrid(
                pageIndex: pageIndex,
                inkMask: inkMask,
                printedMask: printedMask,
                occupancyInk: occupancy(
                    from: inkMask,
                    maskWidth: w,
                    maskHeight: h,
                    cols: InkMaskGrid.occupancyCols,
                    rows: InkMaskGrid.occupancyRows
                ),
                occupancyPrinted: occupancy(
                    from: printedMask,
                    maskWidth: w,
                    maskHeight: h,
                    cols: InkMaskGrid.occupancyCols,
                    rows: InkMaskGrid.occupancyRows
                )
            )
        }
    }
    #endif

    // MARK: - Subtraction (pure, testable)

    /// Per-pixel "the student added this": 1 where the blank was lighter than
    /// the student by at least `inkThreshold`, 0 elsewhere.
    ///
    /// Printed ink is excluded twice over. First because it is in both images,
    /// so the difference is ~0; and then explicitly, by dilating the template's
    /// dark mask one pixel and skipping those positions. The dilation is the
    /// part that matters: without it, one pixel of misalignment turns the edge
    /// of every printed glyph into a one-pixel ring of "student ink", and a page
    /// of questions becomes a page of blocks.
    ///
    /// - Parameter width: row stride of the buffers. Pass 0 only when the row
    ///   structure is unknown (raw arithmetic); it disables the dilation.
    /// - Returns: a buffer the same length as `template`; mismatched inputs are
    ///   compared only over their common prefix and never crash.
    static func subtract(template: [UInt8], student: [UInt8], width: Int = 0) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: template.count)
        let n = min(template.count, student.count)
        guard n > 0 else { return out }

        var printed: [UInt8]?
        if width > 0, template.count >= width, template.count % width == 0 {
            let dark = darkMask(template, width: width, height: template.count / width)
            printed = dilate(dark, width: width, height: template.count / width)
        }

        for i in 0..<n {
            if let printed, printed[i] != 0 { continue }
            if Int(template[i]) - Int(student[i]) >= inkThreshold { out[i] = 1 }
        }
        return out
    }

    // MARK: - Alignment

    /// The (dx, dy) that best maps the template onto the student page.
    ///
    /// Both directions are searched because either image may be the one that
    /// moved. Ties resolve to the shift found first (dy then dx ascending), so
    /// the answer is deterministic.
    static func alignmentShift(
        template: [UInt8],
        student: [UInt8],
        width: Int,
        height: Int
    ) -> (dx: Int, dy: Int) {
        let radius = alignmentRadius
        guard width > 2 * radius, height > 2 * radius,
              template.count >= width * height,
              student.count >= width * height else { return (0, 0) }

        var best = (dx: 0, dy: 0)
        var bestScore = Int.max

        for dy in -radius...radius {
            for dx in -radius...radius {
                var score = 0
                var y = radius
                while y < height - radius {
                    let row = y * width
                    var x = radius
                    while x < width - radius {
                        let t = Int(template[(y - dy) * width + (x - dx)])
                        score += abs(t - Int(student[row + x]))
                        x += alignmentSampleStep
                    }
                    y += alignmentSampleStep
                }
                if score < bestScore {
                    bestScore = score
                    best = (dx, dy)
                }
            }
        }
        return best
    }

    /// The template translated by (dx, dy); pixels shifted in from outside the
    /// frame are paper white so they can never read as ink.
    static func shifted(_ gray: [UInt8], dx: Int, dy: Int, width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height)
        guard gray.count >= width * height else { return out }
        for y in 0..<height {
            let sy = y - dy
            guard sy >= 0, sy < height else { continue }
            for x in 0..<width {
                let sx = x - dx
                guard sx >= 0, sx < width else { continue }
                out[y * width + x] = gray[sy * width + sx]
            }
        }
        return out
    }

    // MARK: - Thresholding

    /// Adaptive ink: darker than the mean of the surrounding 15x15 window by
    /// more than `adaptiveBias`. The mean is read from an integral image so the
    /// cost is four array reads per pixel regardless of window size.
    static func adaptiveInk(_ gray: [UInt8], width: Int, height: Int) -> [UInt8] {
        guard width > 2, height > 2, gray.count >= width * height else { return [] }
        let stride = width + 1
        var integral = [Int32](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var rowSum: Int32 = 0
            let base = (y + 1) * stride
            let previous = y * stride
            let row = y * width
            for x in 0..<width {
                rowSum += Int32(gray[row + x])
                integral[base + x + 1] = integral[previous + x + 1] + rowSum
            }
        }

        let half = adaptiveWindow / 2
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let y0 = max(0, y - half)
            let y1 = min(height, y + half + 1)
            for x in 0..<width {
                let x0 = max(0, x - half)
                let x1 = min(width, x + half + 1)
                let area = (x1 - x0) * (y1 - y0)
                guard area > 0 else { continue }
                let sum = integral[y1 * stride + x1]
                    - integral[y0 * stride + x1]
                    - integral[y1 * stride + x0]
                    + integral[y0 * stride + x0]
                let mean = Int(sum) / area
                if Int(gray[y * width + x]) < mean - adaptiveBias {
                    out[y * width + x] = 1
                }
            }
        }
        return out
    }

    /// 1 where the template is printed ink.
    static func darkMask(_ gray: [UInt8], width: Int, height: Int) -> [UInt8] {
        let count = min(gray.count, width * height)
        var out = [UInt8](repeating: 0, count: count)
        for i in 0..<count where gray[i] < templateDarkThreshold {
            out[i] = 1
        }
        return out
    }

    /// 3x3 binary dilation, separable (rows then columns).
    static func dilate(_ mask: [UInt8], width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0, mask.count >= width * height else { return mask }
        var horizontal = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                if x > 0 { horizontal[row + x - 1] = 1 }
                horizontal[row + x] = 1
                if x + 1 < width { horizontal[row + x + 1] = 1 }
            }
        }
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            let above = (y - 1) * width
            let below = (y + 1) * width
            for x in 0..<width where horizontal[row + x] != 0 {
                if y > 0 { out[above + x] = 1 }
                out[row + x] = 1
                if y + 1 < height { out[below + x] = 1 }
            }
        }
        return out
    }

    // MARK: - Downsampling

    /// Shrinks a binary buffer to `toWidth` x `toHeight`, keeping a cell when
    /// *any* source pixel inside it is inked.
    ///
    /// Any-ink rather than a majority: at 192 cells across a 1600 px page there
    /// are eight source pixels per cell, and a pencil stroke is one of them.
    /// Dropping every cell that disagrees loses exactly the light writing the
    /// teacher wants marked. The mask is a presence test, not a measurement.
    static func downsample(
        _ binary: [UInt8],
        srcWidth: Int,
        srcHeight: Int,
        toWidth: Int,
        toHeight: Int
    ) -> [UInt8] {
        guard srcWidth > 0, srcHeight > 0, toWidth > 0, toHeight > 0,
              binary.count >= srcWidth * srcHeight else {
            return [UInt8](repeating: 0, count: max(0, toWidth * toHeight))
        }
        var out = [UInt8](repeating: 0, count: toWidth * toHeight)
        for row in 0..<toHeight {
            let y0 = row * srcHeight / toHeight
            let y1 = max(y0 + 1, (row + 1) * srcHeight / toHeight)
            for column in 0..<toWidth {
                let x0 = column * srcWidth / toWidth
                let x1 = max(x0 + 1, (column + 1) * srcWidth / toWidth)
                scan: for y in y0..<min(y1, srcHeight) {
                    let base = y * srcWidth
                    for x in x0..<min(x1, srcWidth) where binary[base + x] != 0 {
                        out[row * toWidth + column] = 1
                        break scan
                    }
                }
            }
        }
        return out
    }

    /// Box-sums a mask into the coarse occupancy grid: 1 when the cell holds
    /// any ink at all.
    static func occupancy(
        from mask: [UInt8],
        maskWidth: Int,
        maskHeight: Int,
        cols: Int,
        rows: Int
    ) -> [UInt8] {
        guard maskWidth > 0, maskHeight > 0, cols > 0, rows > 0,
              mask.count >= maskWidth * maskHeight else {
            return [UInt8](repeating: 0, count: max(0, cols * rows))
        }
        var out = [UInt8](repeating: 0, count: cols * rows)
        for row in 0..<rows {
            let r0 = row * maskHeight / rows
            let r1 = max(r0 + 1, (row + 1) * maskHeight / rows)
            for column in 0..<cols {
                let c0 = column * maskWidth / cols
                let c1 = max(c0 + 1, (column + 1) * maskWidth / cols)
                scan: for r in r0..<min(r1, maskHeight) {
                    let base = r * maskWidth
                    for c in c0..<min(c1, maskWidth) where mask[base + c] != 0 {
                        out[row * cols + column] = 1
                        break scan
                    }
                }
            }
        }
        return out
    }

    // MARK: - Margin debris

    /// Clears every 8-connected component that touches the outer margin.
    ///
    /// A phone camera leaves a dark band at the frame edge, and on a page shot
    /// slightly askew that band survives the adaptive threshold as a long, thin
    /// component along one side. It is always the largest thing on the page and
    /// never writing, so it goes.
    static func removeMarginComponents(_ mask: inout [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, mask.count >= width * height else { return }
        let marginCols = max(1, Int((CGFloat(width) * marginFraction).rounded(.up)))
        let marginRows = max(1, Int((CGFloat(height) * marginFraction).rounded(.up)))

        var visited = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        var component: [Int] = []

        for start in 0..<(width * height) {
            guard mask[start] != 0, !visited[start] else { continue }
            visited[start] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            component.removeAll(keepingCapacity: true)

            var touchesMargin = false
            while let index = stack.popLast() {
                component.append(index)
                let y = index / width
                let x = index % width
                if x < marginCols || x >= width - marginCols || y < marginRows || y >= height - marginRows {
                    touchesMargin = true
                }
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < height else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < width else { continue }
                        let next = ny * width + nx
                        if mask[next] != 0, !visited[next] {
                            visited[next] = true
                            stack.append(next)
                        }
                    }
                }
            }

            if touchesMargin {
                for index in component { mask[index] = 0 }
            }
        }
    }

    // MARK: - Bitmap work

    #if canImport(UIKit)
    /// One page at most `maxEdge` on the long edge, as 8-bit grayscale.
    /// Never upscales — a small page stays small.
    private static func grayscale(
        _ image: UIImage,
        maxEdge: Int
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let longSide = max(cg.width, cg.height)
        let scale = min(1.0, Double(maxEdge) / Double(longSide))
        let width = max(1, Int((Double(cg.width) * scale).rounded()))
        let height = max(1, Int((Double(cg.height) * scale).rounded()))
        return grayscale(cg, width: width, height: height)
    }

    /// The page drawn into a grayscale context of exactly `width` x `height`.
    ///
    /// The bytes are copied out of the context before the pool drains, so the
    /// CGContext's 262 KB backing store is released at the end of this call
    /// rather than at the end of the pipeline.
    private static func grayscale(
        _ cg: CGImage,
        width: Int,
        height: Int
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        autoreleasepool { () -> (pixels: [UInt8], width: Int, height: Int)? in
            guard width > 0, height > 0, let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return nil }

            context.interpolationQuality = .high
            // Paper is white; anything the image does not cover must read as
            // blank, not as black ink.
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let data = context.data else { return nil }

            let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
            let pixels = Array(UnsafeBufferPointer(start: bytes, count: width * height))
            return (pixels, width, height)
        }
    }
    #endif
}

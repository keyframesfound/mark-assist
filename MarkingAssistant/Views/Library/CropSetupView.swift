import SwiftData
import SwiftUI
import UIKit

/// The teacher draws the question areas themselves, on the blank paper.
///
/// Question-by-question mode used to guess its crop from OCR and the vision
/// pass. On a worksheet that guess is mostly right and occasionally wrong, and
/// a wrong crop means a whole class of cards framed around the wrong lines.
/// This screen hands the framing over: drag a rectangle around a question once,
/// tick the rubric rows it answers, and every student's card shows exactly that.
///
/// The blank pages are stacked into one continuous sheet, so a crop that runs
/// over a page break is drawn in a single gesture instead of being split by a
/// page turn. Segments are still what gets saved — the sheet is only how it is
/// drawn.
struct CropSetupView: View {
    let assignment: Assignment

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var crops: [QuestionCrop] = []
    @State private var selectedID: UUID?
    @State private var zoom: CGFloat = 1
    @State private var draft: CGRect?
    @State private var live: LiveRect?
    @State private var interaction: Interaction = .none

    private struct LiveRect: Equatable {
        var id: UUID
        var rect: CGRect
    }

    private enum Interaction: Equatable {
        case none
        case drawing(start: CGPoint)
        /// `grab` is where inside the crop the finger landed; `origin` is the
        /// rect when the drag began. Both are fixed for the whole drag, which
        /// is what stops the rectangle running away from the finger.
        case moving(id: UUID, grab: CGSize, origin: CGRect)
        /// `offset` is how far from the edge the Pencil landed, so the drag
        /// starts from the current size instead of jumping to the touch point.
        case resizingHeight(id: UUID, origin: CGRect, offset: CGFloat)
        case resizingWidth(id: UUID, origin: CGRect, offset: CGFloat)
    }

    // MARK: Model helpers

    private var specs: [QuestionSpec] {
        assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
    }

    private var selectedCrop: QuestionCrop? {
        guard let selectedID else { return nil }
        return crops.first { $0.id == selectedID }
    }

    private var coveredRefs: Set<String> {
        Set(crops.flatMap(\.questionRefs))
    }

    private var uncoveredRefs: [String] {
        specs.map(\.questionRef).filter { !coveredRefs.contains($0) }
    }

    private var isComplete: Bool {
        guard !specs.isEmpty else { return false }
        let all = Set(specs.map(\.questionRef))
        let counts = crops.flatMap(\.questionRefs)
        return Set(counts) == all
            && counts.count == all.count
            && crops.allSatisfy { !$0.segments.isEmpty && !$0.questionRefs.isEmpty }
    }

    // MARK: Canvas geometry

    /// Where every page sits on the one continuous sheet, in points.
    private struct Canvas {
        let pageWidth: CGFloat
        let pageHeight: CGFloat
        let pageCount: Int

        var height: CGFloat { pageHeight * CGFloat(pageCount) }

        /// The crop as one rectangle, from the top of its first page slice to
        /// the bottom of its last. Width comes from the first slice; the
        /// sidebar edits width for the whole area.
        func rect(for crop: QuestionCrop) -> CGRect {
            let segments = crop.orderedSegments
            guard let first = segments.first, let last = segments.last else { return .zero }
            let x = CGFloat(first.x) * pageWidth
            let width = max(CGFloat(first.width) * pageWidth, pageWidth * 0.10)
            let top = CGFloat(first.pageIndex) * pageHeight + CGFloat(first.y) * pageHeight
            let bottom = CGFloat(last.pageIndex) * pageHeight
                + CGFloat(last.y + last.height) * pageHeight
            return CGRect(
                x: x,
                y: top,
                width: width,
                height: max(bottom - top, pageHeight * 0.04)
            )
        }

        /// Slices a sheet rectangle back into one segment per page it touches.
        func segments(for rect: CGRect) -> [CropSegment] {
            let top = max(rect.minY, 0)
            let bottom = min(rect.maxY, height)
            guard bottom - top > 2 else { return [] }
            let x = min(max(rect.minX / pageWidth, 0), 0.93)
            let width = min(max(rect.width / pageWidth, 0.06), 1 - x)

            var result: [CropSegment] = []
            for index in 0..<pageCount {
                let pageTop = CGFloat(index) * pageHeight
                let pageBottom = pageTop + pageHeight
                let sliceTop = max(top, pageTop)
                let sliceBottom = min(bottom, pageBottom)
                // A sliver of a page is noise, not a segment.
                guard sliceBottom - sliceTop > 1 else { continue }
                let y = (sliceTop - pageTop) / pageHeight
                let h = min((sliceBottom - sliceTop) / pageHeight, 1 - y)
                result.append(CropSegment(pageIndex: index, x: x, y: y, width: width, height: h))
            }
            return result
        }

        func clamp(_ rect: CGRect) -> CGRect {
            var next = rect
            next.size.width = min(max(next.width, pageWidth * 0.10), pageWidth)
            next.size.height = min(max(next.height, pageHeight * 0.04), height)
            next.origin.x = min(max(next.minX, 0), pageWidth - next.width)
            next.origin.y = min(max(next.minY, 0), height - next.height)
            return next
        }
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(MAColor.hairline)
            HStack(spacing: 0) {
                sheetArea
                Divider().overlay(MAColor.hairline)
                sidebar
                    .frame(width: 330)
            }
        }
        .background(MAColor.surface)
        .onAppear(perform: load)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Cancel") { dismiss() }
                .font(.maLabelMD)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .accessibilityIdentifier("cropCancel")

            VStack(alignment: .leading, spacing: 1) {
                Text("Draw the Question Areas")
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                Text("One continuous sheet · Pencil draws · finger moves")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    setZoom(zoom - 0.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .disabled(zoom <= 1.001)
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.maCaption.monospacedDigit())
                    .frame(width: 46)
                Button {
                    setZoom(zoom + 0.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .disabled(zoom >= 2.51)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(MAColor.primary)
            .buttonStyle(.plain)

            Button {
                save()
            } label: {
                Text(isComplete ? "Save Crops" : "\(uncoveredRefs.count) left to tick")
                    .font(.maLabelMD)
            }
            .buttonStyle(.borderedProminent)
            .tint(MAColor.primary)
            .disabled(!isComplete)
            .accessibilityIdentifier("cropSave")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: Sheet

    private var sheetArea: some View {
        GeometryReader { geo in
            let canvas = makeCanvas(in: geo.size)
            sheet(canvas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MAColor.surfaceContainer.opacity(0.55))
    }

    private func makeCanvas(in size: CGSize) -> Canvas {
        let images = (0..<max(assignment.blankPaperPageCount, 1)).map { blankPageImage($0) }
        let aspect = images.compactMap { $0 }.first.map {
            $0.size.height / max($0.size.width, 1)
        } ?? 1.414
        let usableWidth = max(size.width - 48, 220)
        let pageWidth = min(usableWidth, 900)
        return Canvas(
            pageWidth: pageWidth,
            pageHeight: pageWidth * aspect,
            pageCount: max(assignment.blankPaperPageCount, 1)
        )
    }

    private func sheet(_ canvas: Canvas) -> some View {
        ScrollView([.vertical, .horizontal], showsIndicators: zoom > 1.001) {
            ZStack(alignment: .topLeading) {
                ForEach(0..<canvas.pageCount, id: \.self) { index in
                    pageImage(index, canvas: canvas)
                        .offset(y: CGFloat(index) * canvas.pageHeight)
                }

                pageBreaks(canvas)
                cropShapes(canvas)
                draftShape(canvas)
                drawingSurface(canvas)
                selectedControls(canvas)
            }
            .frame(width: canvas.pageWidth, height: canvas.height, alignment: .topLeading)
            .coordinateSpace(name: "cropCanvas")
            .background(PencilOnlyScrollLock())
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(
                width: canvas.pageWidth * zoom,
                height: canvas.height * zoom,
                alignment: .topLeading
            )
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onEnded { value in
                    setZoom(zoom * value.magnification)
                }
        )
        .accessibilityIdentifier("cropPageCanvas")
    }

    private func pageImage(_ index: Int, canvas: Canvas) -> some View {
        Group {
            if let image = blankPageImage(index) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Rectangle().fill(MAColor.surfaceLowest)
            }
        }
        .frame(width: canvas.pageWidth, height: canvas.pageHeight)
    }

    /// Hairlines and page numbers, so the teacher still knows where the paper
    /// breaks — without those breaks interrupting the drag.
    private func pageBreaks(_ canvas: Canvas) -> some View {
        ForEach(0..<canvas.pageCount, id: \.self) { index in
            ZStack(alignment: .topLeading) {
                if index > 0 {
                    Rectangle()
                        .fill(MAColor.outline.opacity(0.45))
                        .frame(width: canvas.pageWidth, height: 1)
                }
                Text("\(index + 1)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .frame(width: 22, height: 22)
                    .background(MAColor.surfaceLowest.opacity(0.9), in: RoundedRectangle(cornerRadius: 5))
                    .offset(x: 4, y: 6)
            }
            .frame(width: canvas.pageWidth, height: 1, alignment: .topLeading)
            .offset(y: CGFloat(index) * canvas.pageHeight)
            .allowsHitTesting(false)
        }
    }

    // MARK: Crops on the sheet

    private func cropShapes(_ canvas: Canvas) -> some View {
        ForEach(crops) { crop in
            let rect = live?.id == crop.id ? (live?.rect ?? .zero) : canvas.rect(for: crop)
            let isSelected = crop.id == selectedID
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill((isSelected ? MAInk.pen : MAColor.primary).opacity(isSelected ? 0.10 : 0.045))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isSelected ? MAInk.pen : MAColor.primary.opacity(0.55),
                            style: StrokeStyle(lineWidth: isSelected ? 2 : 1.2, dash: [6, 4])
                        )
                }
                .overlay(alignment: .topLeading) {
                    Text(crop.label)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isSelected ? MAColor.onPrimary : MAColor.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(isSelected ? MAInk.pen : MAColor.surfaceLowest, in: Capsule())
                        .offset(x: 4, y: 4)
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
                .accessibilityIdentifier("cropRegion-\(crop.id.uuidString)")
        }
    }

    @ViewBuilder
    private func draftShape(_ canvas: Canvas) -> some View {
        if let draft {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MAInk.pen.opacity(0.10))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MAInk.pen, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
                .frame(width: draft.width, height: draft.height)
                .position(x: draft.midX, y: draft.midY)
                .allowsHitTesting(false)
        }
    }

    /// The Pencil draws and moves areas; a finger belongs to the scroll view.
    /// The two never fight because they are different touch types, which is
    /// why the old Draw / Move switch is gone.
    private func drawingSurface(_ canvas: Canvas) -> some View {
        CropGestureSurface(
            touch: .pencil,
            onChanged: { point in
                if interaction == .none {
                    begin(at: point, canvas)
                }
                update(to: point, canvas)
            },
            onEnded: { _ in finish(canvas) },
            onCancelled: { cancel() },
            onTap: { point in select(at: point, canvas) }
        )
        .frame(width: canvas.pageWidth, height: canvas.height, alignment: .topLeading)
        .accessibilityIdentifier("cropDrawingSurface")
    }

    /// Where the two grips sit, in sheet points — and the only definition of
    /// them. The bars are drawn from these rects and the drawing surface
    /// hit-tests the same ones, so an edge can never be visible in one place
    /// and grabbed in another.
    ///
    /// Each centre is clamped inside the sheet, and the target is 44 pt across
    /// centred on the bar, so the Pencil has something to land on even when
    /// the area touches a page edge.
    private func grips(for rect: CGRect, canvas: Canvas) -> (height: CGRect, width: CGRect) {
        let heightCentre = CGPoint(
            x: min(max(rect.midX, 28), canvas.pageWidth - 28),
            y: min(max(rect.maxY + 9, 22), canvas.height - 22)
        )
        let widthCentre = CGPoint(
            x: min(max(rect.maxX + 9, 22), canvas.pageWidth - 22),
            y: min(max(rect.midY, 28), canvas.height - 28)
        )
        return (
            CGRect(x: heightCentre.x - 28, y: heightCentre.y - 22, width: 56, height: 44),
            CGRect(x: widthCentre.x - 22, y: widthCentre.y - 28, width: 44, height: 56)
        )
    }

    /// The bars and the delete chip for the selected area. Nothing here takes
    /// a touch: the pencil surface underneath owns drawing, moving and both
    /// resizes, which is why the two bars behave identically.
    @ViewBuilder
    private func selectedControls(_ canvas: Canvas) -> some View {
        if let crop = selectedCrop {
            let rect = live?.id == crop.id ? (live?.rect ?? .zero) : canvas.rect(for: crop)
            let grips = grips(for: rect, canvas: canvas)

            resizeHandle(width: 46, height: 10, help: "Drag to change the height")
                .allowsHitTesting(false)
                .position(x: grips.height.midX, y: grips.height.midY)

            resizeHandle(width: 10, height: 46, help: "Drag to change the width")
                .allowsHitTesting(false)
                .position(x: grips.width.midX, y: grips.width.midY)

            deleteButton(crop)
                .position(x: rect.maxX, y: rect.minY)
        }
    }

    private func deleteButton(_ crop: QuestionCrop) -> some View {
        Button {
            delete(crop.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .black))
                .foregroundStyle(MAColor.onErrorContainer)
                .frame(width: 26, height: 26)
                .background(MAColor.errorContainer, in: Circle())
                .overlay {
                    Circle().strokeBorder(MAColor.surfaceLowest, lineWidth: 2)
                }
                .contentShape(Circle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete this area")
        .accessibilityIdentifier("cropDeleteButton")
    }

    private func resizeHandle(width: CGFloat, height: CGFloat, help: String) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(MAInk.pen)
            .frame(width: width, height: height)
            .overlay {
                Capsule()
                    .fill(MAColor.onPrimary.opacity(0.85))
                    .frame(
                        width: width > height ? 18 : 3,
                        height: width > height ? 3 : 18
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MAColor.surfaceLowest.opacity(0.9), lineWidth: 1.5)
            }
            .contentShape(Rectangle().inset(by: -14))
            .accessibilityLabel(help)
    }

    // MARK: Gestures

    /// A tap picks the area under the Pencil, or clears the selection.
    ///
    /// This is the whole point of the tap: `begin(at:)` only runs when the
    /// Pencil moves, so without a tap recogniser an existing area could never
    /// be selected again once it lost the selection.
    private func select(at point: CGPoint, _ canvas: Canvas) {
        if let crop = selectedCrop {
            let rect = canvas.rect(for: crop)
            let grips = grips(for: rect, canvas: canvas)
            // A tick on a bar is a resize that never moved; keep the area
            // selected instead of treating it as a tap on the page.
            if grips.height.contains(point) || grips.width.contains(point) { return }
        }
        if let hit = crops.reversed().first(where: { canvas.rect(for: $0).contains(point) }) {
            selectedID = hit.id
            MAHaptic.fire(.light)
        } else {
            selectedID = nil
        }
    }

    private func begin(at point: CGPoint, _ canvas: Canvas) {
        // An edge of the selected area wins over moving it. The two grips can
        // overlap on a short or narrow area, so the nearer centre decides: a
        // press aimed at the height bar can never be taken by the width one.
        if let crop = selectedCrop {
            let selectedRect = canvas.rect(for: crop)
            let grips = grips(for: selectedRect, canvas: canvas)
            var chosen: (interaction: Interaction, distance: CGFloat)?
            for (interaction, grip) in [
                (
                    Interaction.resizingHeight(
                        id: crop.id,
                        origin: selectedRect,
                        offset: point.y - selectedRect.maxY
                    ),
                    grips.height
                ),
                (
                    Interaction.resizingWidth(
                        id: crop.id,
                        origin: selectedRect,
                        offset: point.x - selectedRect.maxX
                    ),
                    grips.width
                ),
            ] where grip.contains(point) {
                let dx = point.x - grip.midX
                let dy = point.y - grip.midY
                let distance = dx * dx + dy * dy
                if chosen == nil || distance < chosen!.distance {
                    chosen = (interaction, distance)
                }
            }
            if let chosen {
                selectedID = crop.id
                interaction = chosen.interaction
                MAHaptic.fire(.light)
                return
            }
        }

        for crop in crops.reversed() {
            let rect = canvas.rect(for: crop)
            guard rect.contains(point) else { continue }
            selectedID = crop.id
            interaction = .moving(
                id: crop.id,
                grab: CGSize(width: point.x - rect.minX, height: point.y - rect.minY),
                origin: rect
            )
            MAHaptic.fire(.light)
            return
        }
        selectedID = nil
        interaction = .drawing(start: point)
        draft = CGRect(origin: point, size: .zero)
    }

    private func update(to point: CGPoint, _ canvas: Canvas) {
        switch interaction {
        case .none:
            break
        case .drawing(let start):
            draft = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
        case .moving(let id, let grab, let origin):
            var next = origin
            next.origin.x = point.x - grab.width
            next.origin.y = point.y - grab.height
            live = LiveRect(id: id, rect: canvas.clamp(next))
        case .resizingHeight(let id, let origin, let offset):
            var next = origin
            next.size.height = max(point.y - offset - origin.minY, canvas.pageHeight * 0.05)
            live = LiveRect(id: id, rect: canvas.clamp(next))
        case .resizingWidth(let id, let origin, let offset):
            var next = origin
            next.size.width = max(point.x - offset - origin.minX, canvas.pageWidth * 0.12)
            live = LiveRect(id: id, rect: canvas.clamp(next))
        }
    }

    /// A cancelled or failed gesture leaves nothing behind — otherwise the
    /// next drag would think one was already in flight.
    private func cancel() {
        interaction = .none
        draft = nil
        live = nil
    }

    private func finish(_ canvas: Canvas) {
        let current = interaction
        let live = self.live
        interaction = .none
        defer { draft = nil; self.live = nil }

        if case .drawing = current {
            guard let draft else { return }
            let rect = canvas.clamp(draft)
            guard rect.width > canvas.pageWidth * 0.06,
                  rect.height > canvas.pageHeight * 0.03 else { return }
            let segments = canvas.segments(for: rect)
            guard !segments.isEmpty else { return }
            let crop = QuestionCrop(
                questionRefs: [],
                segments: segments,
                sortOrder: crops.count
            )
            withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
                crops.append(crop)
            }
            selectedID = crop.id
            MAHaptic.fire(.light)
            return
        }

        guard let live,
              let index = crops.firstIndex(where: { $0.id == live.id })
        else { return }
        let segments = canvas.segments(for: live.rect)
        guard !segments.isEmpty else { return }
        crops[index].segments = segments
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Questions")
                    .font(.maLabelSM)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(MAColor.outline)
                Text(selectedCrop == nil
                     ? "Draw a rectangle with the Pencil, then tick the rows it answers."
                     : "Tick the rows inside \(selectedCrop?.label ?? "this area").")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                if !isComplete, !uncoveredRefs.isEmpty {
                    Text("\(uncoveredRefs.count) not ticked: \(uncoveredRefs.map(QuestionRef.display).joined(separator: ", "))")
                        .font(.maCaption.weight(.semibold))
                        .foregroundStyle(MAColor.error)
                        .accessibilityIdentifier("cropMissingRefs")
                }
            }
            .padding(16)

            Divider().overlay(MAColor.hairline)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(specs) { spec in
                        questionRow(spec)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            if let crop = selectedCrop {
                Divider().overlay(MAColor.hairline)
                selectedCropControls(crop)
                    .padding(14)
            }
        }
        .background(MAColor.surfaceLowest)
    }

    private func questionRow(_ spec: QuestionSpec) -> some View {
        let owner = crops.first { $0.questionRefs.contains(spec.questionRef) }
        let mine = selectedID != nil && owner?.id == selectedID
        return Button {
            guard let selectedID else { return }
            toggle(spec.questionRef, on: selectedID)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: mine ? "checkmark.circle.fill"
                      : owner == nil ? "circle" : "circle.dashed")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(mine ? MAColor.primary
                                     : owner == nil ? MAColor.outline : MAColor.onSurfaceVariant)
                VStack(alignment: .leading, spacing: 1) {
                    Text(QuestionRef.display(spec.questionRef))
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    if let owner, !mine {
                        Text("in \(owner.label)")
                            .font(.maCaption)
                            .foregroundStyle(MAColor.outline)
                    }
                }
                Spacer()
                Text(Format.mark(spec.maxMark))
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(mine ? MAColor.secondaryContainer : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectedID == nil)
        .accessibilityIdentifier("cropQuestion-\(QuestionRef.display(spec.questionRef))")
    }

    private func selectedCropControls(_ crop: QuestionCrop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(crop.questionRefs.sorted().map(QuestionRef.display).joined(separator: ", "))
                    .font(.maLabelMD)
                    .lineLimit(2)
                Spacer()
                Text(crop.label)
                    .font(.maCaption.weight(.semibold))
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }

            HStack(spacing: 8) {
                Text("\(crop.segments.count) page\(crop.segments.count == 1 ? "" : "s")")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.outline)
                Spacer()
                Button(role: .destructive) {
                    delete(crop.id)
                } label: {
                    Label("Delete area", systemImage: "trash")
                        .font(.maCaption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("cropDelete")
            }

            Text("Pencil draws, moves and resizes · finger pans and zooms")
                .font(.maCaption)
                .foregroundStyle(MAColor.outline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private func toggle(_ ref: String, on cropID: UUID) {
        // A row belongs to one area only: ticking here takes it away there.
        for index in crops.indices where crops[index].id != cropID {
            crops[index].questionRefs.removeAll { $0 == ref }
        }
        guard let index = crops.firstIndex(where: { $0.id == cropID }) else { return }
        if let existing = crops[index].questionRefs.firstIndex(of: ref) {
            crops[index].questionRefs.remove(at: existing)
        } else {
            crops[index].questionRefs.append(ref)
            crops[index].questionRefs.sort()
        }
        MAHaptic.fire(.light)
    }

    private func delete(_ cropID: UUID) {
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            crops.removeAll { $0.id == cropID }
        }
        if selectedID == cropID { selectedID = nil }
        MAHaptic.fire(.light)
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            zoom = min(max(value, 1), 2.5)
        }
        // Zoomed in, the sheet no longer fits; the finger pans it at any
        // zoom, so there is nothing to switch.
    }

    private func load() {
        crops = assignment.crops
        selectedID = nil
    }

    private func save() {
        guard isComplete else { return }
        assignment.crops = crops
        try? modelContext.save()
        MAHaptic.fire(.success)
        dismiss()
        // The papers are already queued; the rubric was read before the crops
        // existed. Start the queue the teacher was waiting on.
        if assignment.schemeStatus == .ready,
           assignment.submissions.contains(where: { $0.status == .queued }) {
            Task { await MarkingQueueActor.shared.processQueued(assignment: assignment, in: modelContext) }
        }
    }

    private func blankPageImage(_ index: Int) -> UIImage? {
        guard let blank = assignment.blankPaperRelativePath else { return nil }
        let base = (blank as NSString).deletingLastPathComponent
        let relative = base.isEmpty ? "page_\(index).jpg" : "\(base)/page_\(index).jpg"
        return PDFProcessingService.shared.loadPageImage(relativePath: relative)
    }
}

// MARK: - Touch surface

/// A transparent surface that reports a drag in sheet ("cropCanvas")
/// coordinates and accepts one touch type only.
///
/// The Pencil draws and moves areas; a finger pans the sheet. Refusing the
/// other type at hit-test time is what keeps the two apart without a Draw /
/// Move switch: a finger falls through to the scroll view, and a Pencil never
/// reaches the resize bars.
private struct CropGestureSurface: UIViewRepresentable {
    enum TouchKind { case pencil, finger }

    var touch: TouchKind
    /// Keep the enclosing scroll view still until this drag fails, so a
    /// resize cannot turn into a page pan halfway through.
    var blocksScroll: Bool = false
    /// The view's top-left corner in sheet coordinates, so the reported point
    /// is in the same space the crops live in.
    var canvasOrigin: CGPoint = .zero
    var onChanged: (CGPoint) -> Void
    var onEnded: (CGPoint) -> Void
    var onCancelled: () -> Void
    /// A press that never moved. A pan only begins once the Pencil travels,
    /// so a plain tap is invisible to `onChanged`.
    var onTap: ((CGPoint) -> Void)?

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        apply(to: view)
        return view
    }

    func updateUIView(_ view: SurfaceView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: SurfaceView) {
        view.touch = touch
        view.blocksScroll = blocksScroll
        view.canvasOrigin = canvasOrigin
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onCancelled = onCancelled
        view.onTap = onTap
    }

    final class SurfaceView: UIView, UIGestureRecognizerDelegate {
        var touch: TouchKind = .pencil {
            didSet { applyTouchTypes() }
        }
        var blocksScroll = false
        var canvasOrigin: CGPoint = .zero
        var onChanged: ((CGPoint) -> Void)?
        var onEnded: ((CGPoint) -> Void)?
        var onCancelled: (() -> Void)?
        var onTap: ((CGPoint) -> Void)?

        private var pan: UIPanGestureRecognizer!
        private var tap: UITapGestureRecognizer!

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)

            // A drag only begins once the Pencil moves. Tapping an existing
            // area is how it is selected, so a tap needs its own recogniser.
            tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.delegate = self
            addGestureRecognizer(tap)

            applyTouchTypes()
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        /// The touch type decides which view owns the gesture: the other type
        /// must keep travelling to the sheet or the scroll view.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            let touches = event?.allTouches ?? []
            // The touch that just landed is the one in `.began`; older ones
            // may still be in the set and must not decide the hit.
            guard let landed = touches.first(where: { $0.phase == .began })
                    ?? touches.first
            else { return true }
            switch touch {
            case .pencil: return landed.type == .pencil
            case .finger: return landed.type == .direct
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            installRequirementIfNeeded()
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            if hit != nil { installRequirementIfNeeded() }
            return hit
        }

        private func applyTouchTypes() {
            guard pan != nil else { return }
            let type: UITouch.TouchType = touch == .pencil ? .pencil : .direct
            pan.allowedTouchTypes = [NSNumber(value: type.rawValue)]
            tap.allowedTouchTypes = [NSNumber(value: type.rawValue)]
        }

        /// The surface sits at the sheet's origin, so a point in this view is
        /// already a sheet point.
        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            onTap?(recognizer.location(in: self))
        }

        private func installRequirementIfNeeded() {
            guard blocksScroll, window != nil, let scroll = enclosingScrollView() else { return }
            scroll.panGestureRecognizer.require(toFail: pan)
        }

        private func enclosingScrollView() -> UIScrollView? {
            var node: UIView? = superview
            while let current = node {
                if let scroll = current as? UIScrollView { return scroll }
                node = current.superview
            }
            return nil
        }

        /// The surface moves as the edge it resizes moves. Converting a
        /// window point through a origin pinned at touch-down keeps the
        /// reported canvas point stable instead of letting it chase itself.
        private var canvasZeroInWindow: CGPoint?

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            let windowPoint = recognizer.location(in: nil)
            switch recognizer.state {
            case .began:
                let corner = convert(CGPoint.zero, to: nil)
                canvasZeroInWindow = CGPoint(
                    x: corner.x - canvasOrigin.x,
                    y: corner.y - canvasOrigin.y
                )
                onChanged?(point(from: windowPoint))
            case .changed:
                onChanged?(point(from: windowPoint))
            case .ended:
                onEnded?(point(from: windowPoint))
                canvasZeroInWindow = nil
            case .cancelled, .failed:
                canvasZeroInWindow = nil
                onCancelled?()
            default:
                break
            }
        }

        private func point(from windowPoint: CGPoint) -> CGPoint {
            let zero = canvasZeroInWindow ?? {
                let corner = convert(CGPoint.zero, to: nil)
                return CGPoint(x: corner.x - canvasOrigin.x, y: corner.y - canvasOrigin.y)
            }()
            return CGPoint(x: windowPoint.x - zero.x, y: windowPoint.y - zero.y)
        }
    }
}

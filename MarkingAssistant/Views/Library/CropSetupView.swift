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
struct CropSetupView: View {
    let assignment: Assignment

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var crops: [QuestionCrop] = []
    @State private var selectedID: UUID?
    @State private var pageIndex = 0
    @State private var zoom: CGFloat = 1
    @State private var draftRect: CGRect?
    @State private var interaction: Interaction = .none

    private enum Interaction {
        case none
        case drawing(CGPoint)
        case moving(UUID, CGRect)
        case resizing(UUID, CGRect)
    }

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

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(MAColor.hairline)
            HStack(spacing: 0) {
                pageArea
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
                Text("Blank paper · one rectangle per question, tick the rows it answers")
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

    // MARK: Page

    private var pageArea: some View {
        VStack(spacing: 8) {
            pagePager
            GeometryReader { geo in
                let available = CGSize(
                    width: max(geo.size.width - 36, 200),
                    height: max(geo.size.height - 24, 200)
                )
                pageCanvas(in: available)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.bottom, 12)
        .background(MAColor.surfaceContainer.opacity(0.55))
    }

    private var pagePager: some View {
        HStack(spacing: 14) {
            Button {
                pageIndex = max(pageIndex - 1, 0)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(pageIndex <= 0)
            .accessibilityIdentifier("cropPagePrevious")

            Text("Page \(pageIndex + 1) of \(max(assignment.blankPaperPageCount, 1))")
                .font(.maLabelMD.monospacedDigit())

            Button {
                pageIndex = min(pageIndex + 1, max(assignment.blankPaperPageCount, 1) - 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(pageIndex >= max(assignment.blankPaperPageCount, 1) - 1)
            .accessibilityIdentifier("cropPageNext")
        }
        .foregroundStyle(MAColor.primary)
        .padding(.top, 10)
    }

    private func pageCanvas(in available: CGSize) -> some View {
        let image = blankPageImage(pageIndex)
        let aspect = image.map { $0.size.height / max($0.size.width, 1) } ?? 1.414
        let baseWidth = min(available.width, available.height / aspect)
        let baseHeight = baseWidth * aspect
        let width = baseWidth * zoom
        let height = baseHeight * zoom

        return ScrollView([.horizontal, .vertical], showsIndicators: zoom > 1.001) {
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: baseWidth, height: baseHeight)
                } else {
                    Rectangle()
                        .fill(MAColor.surfaceLowest)
                        .frame(width: baseWidth, height: baseHeight)
                }

                segmentsOverlay(width: baseWidth, height: baseHeight)
                draftOverlay(width: baseWidth, height: baseHeight)
                drawingSurface(width: baseWidth, height: baseHeight)
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .scaleEffect(zoom, anchor: .topLeading)
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onEnded { value in
                    setZoom(zoom * value.magnification)
                }
        )
        .accessibilityIdentifier("cropPageCanvas")
    }

    @ViewBuilder
    private func segmentsOverlay(width: CGFloat, height: CGFloat) -> some View {
        ForEach(crops) { crop in
            ForEach(crop.segments.filter { $0.pageIndex == pageIndex }) { segment in
                let rect = CGRect(
                    x: segment.x * width,
                    y: segment.y * height,
                    width: segment.width * width,
                    height: segment.height * height
                )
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
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Circle()
                                .fill(MAInk.pen)
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 8, weight: .black))
                                        .foregroundStyle(MAColor.onPrimary)
                                }
                                .offset(x: 6, y: 6)
                        }
                    }
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityIdentifier("cropRegion-\(crop.id.uuidString)")
            }
        }
    }

    @ViewBuilder
    private func draftOverlay(width: CGFloat, height: CGFloat) -> some View {
        if let draftRect {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MAInk.pen.opacity(0.10))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MAInk.pen, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
                .frame(width: draftRect.width * width, height: draftRect.height * height)
                .position(
                    x: draftRect.midX * width,
                    y: draftRect.midY * height
                )
                .allowsHitTesting(false)
        }
    }

    private func drawingSurface(width: CGFloat, height: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: width, height: height, alignment: .topLeading)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let start = normalized(value.startLocation, width: width, height: height)
                        let current = normalized(value.location, width: width, height: height)
                        if case .none = interaction {
                            begin(at: start, width: width, height: height)
                        }
                        continueInteraction(to: current)
                    }
                    .onEnded { _ in
                        finishInteraction()
                    }
            )
    }

    // MARK: Gestures

    private func begin(at point: CGPoint, width: CGFloat, height: CGFloat) {
        // Handle first: it sits just outside the selected rectangle.
        if let crop = selectedCrop,
           let segment = crop.segments.first(where: { $0.pageIndex == pageIndex }) {
            let handle = CGPoint(
                x: (segment.x + segment.width) * width + 6 / width,
                y: (segment.y + segment.height) * height + 6 / height
            )
            if hypot(handle.x - point.x * width, handle.y - point.y * height) < 34 {
                interaction = .resizing(crop.id, segment.rect)
                return
            }
        }

        for crop in crops.reversed() {
            guard crop.segments.contains(where: {
                $0.pageIndex == pageIndex && $0.rect.contains(point)
            }) else { continue }
            selectedID = crop.id
            if let segment = crop.segments.first(where: { $0.pageIndex == pageIndex }) {
                interaction = .moving(crop.id, segment.rect)
            }
            return
        }

        selectedID = nil
        interaction = .drawing(point)
        draftRect = CGRect(origin: point, size: .zero)
    }

    private func continueInteraction(to point: CGPoint) {
        switch interaction {
        case .none:
            break
        case .drawing(let start):
            draftRect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
        case .moving(let id, let origin):
            guard let index = crops.firstIndex(where: { $0.id == id }),
                  let segmentIndex = crops[index].segments.firstIndex(where: { $0.pageIndex == pageIndex })
            else { return }
            let segment = crops[index].segments[segmentIndex]
            let dx = point.x - origin.midX
            let dy = point.y - origin.midY
            let moved = CGRect(
                x: segment.x + dx,
                y: segment.y + dy,
                width: segment.width,
                height: segment.height
            )
            crops[index].segments[segmentIndex] = clamp(segment, to: moved)
        case .resizing(let id, let origin):
            guard let index = crops.firstIndex(where: { $0.id == id }),
                  let segmentIndex = crops[index].segments.firstIndex(where: { $0.pageIndex == pageIndex })
            else { return }
            var segment = crops[index].segments[segmentIndex]
            segment.width = min(max(point.x - segment.x, 0.08), 1 - segment.x)
            segment.height = min(max(point.y - segment.y, 0.04), 1 - segment.y)
            crops[index].segments[segmentIndex] = segment
        }
    }

    private func finishInteraction() {
        defer { interaction = .none }
        guard case .drawing = interaction, let rect = draftRect else {
            draftRect = nil
            return
        }
        if rect.width > 0.03, rect.height > 0.025 {
            let segment = CropSegment(
                pageIndex: pageIndex,
                x: rect.minX,
                y: rect.minY,
                width: rect.width,
                height: rect.height
            )
            let crop = QuestionCrop(
                questionRefs: [],
                segments: [segment],
                sortOrder: crops.count
            )
            crops.append(crop)
            selectedID = crop.id
        }
        draftRect = nil
    }

    private func normalized(_ point: CGPoint, width: CGFloat, height: CGFloat) -> CGPoint {
        CGPoint(
            x: min(max(point.x / max(width, 1), 0), 1),
            y: min(max(point.y / max(height, 1), 0), 1)
        )
    }

    private func clamp(_ segment: CropSegment, to rect: CGRect) -> CropSegment {
        var next = segment
        next.x = min(max(rect.minX, 0), 1 - segment.width)
        next.y = min(max(rect.minY, 0), 1 - segment.height)
        return next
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
                     ? "Draw a rectangle, then tick the rows it answers."
                     : "Tick the rows inside \(selectedCrop?.label ?? "this area").")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                if !isComplete, !uncoveredRefs.isEmpty {
                    Text("\(uncoveredRefs.count) not ticked: \(uncoveredRefs.joined(separator: ", "))")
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
                    Text(spec.questionRef)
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
        .accessibilityIdentifier("cropQuestion-\(spec.questionRef)")
    }

    private func selectedCropControls(_ crop: QuestionCrop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(crop.questionRefs.sorted().joined(separator: ", "))
                    .font(.maLabelMD)
                    .lineLimit(2)
                Spacer()
                Text(crop.label)
                    .font(.maCaption.weight(.semibold))
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }

            HStack(spacing: 8) {
                Button {
                    continueCrop(crop.id)
                } label: {
                    Label("Continue on next page", systemImage: "arrow.down.doc")
                        .font(.maCaption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(!canContinue(crop))

                Spacer()

                Button(role: .destructive) {
                    delete(crop.id)
                } label: {
                    Label("Delete", systemImage: "trash")
                        .font(.maCaption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("cropDelete")
            }

            Text("Drag to move · corner handle to resize")
                .font(.maCaption)
                .foregroundStyle(MAColor.outline)
        }
    }

    private func canContinue(_ crop: QuestionCrop) -> Bool {
        guard let last = crop.orderedSegments.last else { return false }
        return last.pageIndex + 1 < max(assignment.blankPaperPageCount, 1)
            && !crop.segments.contains { $0.pageIndex == last.pageIndex + 1 }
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

    private func continueCrop(_ cropID: UUID) {
        guard let index = crops.firstIndex(where: { $0.id == cropID }),
              let last = crops[index].orderedSegments.last,
              last.pageIndex + 1 < max(assignment.blankPaperPageCount, 1)
        else { return }
        let next = CropSegment(
            pageIndex: last.pageIndex + 1,
            x: last.x,
            y: 0.02,
            width: last.width,
            height: min(max(last.height, 0.12), 0.3)
        )
        crops[index].segments.append(next)
        pageIndex = next.pageIndex
    }

    private func delete(_ cropID: UUID) {
        crops.removeAll { $0.id == cropID }
        if selectedID == cropID { selectedID = nil }
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            zoom = min(max(value, 1), 2.5)
        }
    }

    private func load() {
        crops = assignment.crops
        if selectedID == nil {
            selectedID = crops.last?.id
        }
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

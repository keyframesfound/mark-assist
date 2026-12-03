import Observation
import SwiftData
import SwiftUI
import UIKit

/// One request to open the marking setup, on a given pane.
///
/// The identity matters: it is what gives each presentation a fresh screen, so
/// a discarded layout draft is never carried into the next visit.
struct MarkingSetupRequest: Identifiable, Hashable {
    let id = UUID()
    let pane: MarkingSetupView.Pane
}

// MARK: - One full-screen place to set up marking

/// The score-box layout and the assignment rubric share a full-screen editor.
struct MarkingSetupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let assignment: Assignment
    let pages: [ReviewPage]
    let onSaveLayouts: ([Int: ScoreBoxCustomization]) throws -> Void
    /// Closing is the caller's decision: from the assignment screen this is a
    /// cover, and from inside a paper it is an overlay on the canvas (a second
    /// full-screen cover presented from the canvas dismisses the canvas).
    let onClose: () -> Void

    let initialPane: Pane

    @State private var rubricVisibility: Bool?
    @State private var draft: [Int: ScoreBoxCustomization]
    @State private var saveError: String?

    private let original: [Int: ScoreBoxCustomization]
    /// The paper's total as it stood when the screen opened. Cancel puts it
    /// back: the field writes live so Save always has the value, and a number
    /// typed on the way to another number ("4" before "42") must not survive
    /// an abandoned visit.
    ///
    /// State, not a plain property: the view is re-initialised on every parent
    /// update, and by then the live total has already moved.
    @State private var originalTotal: Double

    enum Pane {
        case rubric
        case boxes
    }

    init(
        assignment: Assignment,
        pages: [ReviewPage],
        initialPane: Pane = .boxes,
        onSaveLayouts: @escaping ([Int: ScoreBoxCustomization]) throws -> Void,
        onClose: @escaping () -> Void
    ) {
        self.assignment = assignment
        self.pages = pages
        self.onSaveLayouts = onSaveLayouts
        self.onClose = onClose
        let layouts = assignment.scoreBoxLayouts
        self.original = layouts
        _originalTotal = State(initialValue: assignment.maxTotal)
        _draft = State(initialValue: layouts)
        self.initialPane = initialPane
    }

    private var showsRubric: Bool {
        rubricVisibility ?? (horizontalSizeClass == .regular || initialPane == .rubric || pages.isEmpty)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let sidebarWidth = min(330, geometry.size.width)
                let sidebarOverlaysDocument = geometry.size.width < 660
                document
                    .disabled(showsRubric && sidebarOverlaysDocument)
                    .accessibilityHidden(showsRubric && sidebarOverlaysDocument)
                    .padding(.trailing, showsRubric && !sidebarOverlaysDocument ? sidebarWidth : 0)
                    .overlay(alignment: .trailing) {
                        if showsRubric {
                            rubricSidebar.frame(width: sidebarWidth)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(MAColor.hairline)
                                        .frame(width: 1)
                                }
                        }
                    }
            }
            .background(MAColor.surface)
            .navigationTitle("Rubric & Score Boxes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        rubricVisibility = !showsRubric
                    } label: {
                        Label(showsRubric ? "Hide Rubric" : "Show Rubric", systemImage: "sidebar.right")
                    }
                    .accessibilityIdentifier("toggleRubricSidebar")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { _ = save() }
                        .accessibilityIdentifier("saveMarkingSetup")
                }
            }
            .alert("Couldn't Save the Layout", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        .interactiveDismissDisabled(draft != original || assignment.maxTotal != originalTotal)
    }

    private var document: some View {
        Group {
            if pages.isEmpty {
                ContentUnavailableView(
                    "No Marked Page Yet",
                    systemImage: "rectangle.dashed",
                    description: Text("Score boxes appear once a student paper has been marked.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScoreBoxPagesEditor(
                    pages: pages,
                    multipleChoiceRefs: MultipleChoiceMarker.multipleChoiceRefs(in: assignment.questionSpecs),
                    totalField: assignment.totalFieldRect,
                    draft: $draft
                )
            }
        }
        .background(MAColor.surfaceContainer.opacity(0.55))
    }

    private var rubricSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Rubric")
                .font(.maHeadlineSM)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            Text("Changes apply to every student in this assignment.")
                .font(.maCaption)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            Divider().overlay(MAColor.hairline)
            RubricEditorContent(assignment: assignment, onConfirm: confirmRubric)
        }
        .background(MAColor.surface)
        .accessibilityIdentifier("markingSetupRubric")
    }

    /// Leaves without keeping anything this visit changed.
    ///
    /// The layout is a draft, so it is simply dropped. The rubric rows write
    /// to the models as they are edited, as they always have; the one number
    /// this screen introduced — the paper's total — is put back, so a
    /// half-typed value cannot outlive the visit.
    private func cancel() {
        if assignment.maxTotal != originalTotal {
            assignment.maxTotal = originalTotal
            try? modelContext.save()
        }
        onClose()
    }

    /// Saves and closes. Returns false when nothing was closed, so callers
    /// that go on to start marking do not run against an unsaved layout.
    private func save() -> Bool {
        do {
            if draft != original {
                try onSaveLayouts(draft)
            }
            // The rubric writes to the models as it is edited, so this is the
            // point a half-typed row becomes the saved rubric — and the point
            // a ref typed as a symbol is folded back to its paper's spelling.
            _ = QuestionRefRepair.canonicalise(assignment)
            try modelContext.save()
            MAHaptic.fire(.success)
            onClose()
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    /// "Confirm & Start Marking" from the rubric pane: keep the layout too, so
    /// a teacher who arranged boxes first is not asked twice.
    private func confirmRubric() {
        guard save() else { return }
        Task {
            await MarkingQueueActor.shared.processQueued(
                assignment: assignment,
                in: modelContext
            )
        }
    }
}

// MARK: - Scrollable score-box canvas

/// Live zoom state shared between the UIKit zooming scroll view and the toolbar's
/// zoom controls without forcing `ScoreBoxPagesEditor.body` to re-evaluate on
/// every pinch tick.
@Observable
@MainActor
private final class ScoreBoxZoomState {
    var zoom: CGFloat = 1
    weak var scroller: ScoreBoxZoomContainerVC?

    func zoomIn() { scroller?.zoomBy(factor: 1.5) }
    func zoomOut() { scroller?.zoomBy(factor: 1 / 1.5) }
}

private struct ScoreBoxPagesEditor: View {
    let pages: [ReviewPage]
    let multipleChoiceRefs: Set<String>
    let totalField: CGRect?
    @Binding var draft: [Int: ScoreBoxCustomization]

    @State private var mode = ToolMode.move
    @State private var zoomState = ScoreBoxZoomState()

    @State private var selection = ScoreBoxSelection()
    @State private var overlapsAnotherBox = false

    private enum ToolMode: String, CaseIterable, Identifiable {
        case move = "Move"
        case group = "Group"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    modePicker
                    instructions
                    Spacer(minLength: 0)
                    ScoreBoxZoomControls(zoomState: zoomState)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        modePicker
                        Spacer(minLength: 8)
                        ScoreBoxZoomControls(zoomState: zoomState)
                    }
                    instructions
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(MAColor.surface)

            Divider().overlay(MAColor.hairline)

            GeometryReader { geometry in
                let viewportWidth = max(geometry.size.width, 1)
                let basePageWidth = min(max(viewportWidth - 32, 1), 900)
                ScoreBoxZoomScroller(
                    zoomState: zoomState,
                    viewportWidth: viewportWidth,
                    layoutSignature: pageLayoutSignature
                ) {
                    LazyVStack(spacing: 16) {
                        ForEach(pages) { review in
                            let pageIndex = review.page.pageIndex
                            ScoreBoxPageCanvas(
                                review: review,
                                pageWidth: basePageWidth,
                                multipleChoiceRefs: multipleChoiceRefs,
                                totalField: totalField,
                                grouping: mode == .group,
                                selection: $selection,
                                overlapsAnotherBox: $overlapsAnotherBox,
                                customization: Binding(
                                    get: { draft[pageIndex] ?? .init() },
                                    set: { draft[pageIndex] = $0.isEmpty ? nil : $0 }
                                )
                            )
                        }
                    }
                    .padding(16)
                    .frame(minWidth: viewportWidth)
                }
            }

            if mode == .group {
                Divider().overlay(MAColor.hairline)
                groupActions
            }
        }
        .onChange(of: mode) { _, _ in
            selection = .init()
            overlapsAnotherBox = false
        }
        .onChange(of: multipleChoiceRefs) { _, _ in selection = .init() }
    }

    private var pageLayoutSignature: Int {
        var hasher = Hasher()
        for review in pages {
            hasher.combine(review.id)
            hasher.combine(review.page.width)
            hasher.combine(review.page.height)
        }
        return hasher.finalize()
    }

    private var groupActions: some View {
        let groups = selection.boxes.compactMap(\.group)
        let pageIndex = selection.pageIndex ?? 0
        return HStack(spacing: 12) {
            if let index = selection.pageIndex {
                Text("Page \(index + 1)")
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Spacer(minLength: 0)
            Button("Ungroup") {
                applyGrouping(groups: groups)
            }
            .disabled(groups.isEmpty)
            .accessibilityIdentifier("ungroup-\(pageIndex)")

            Button("Group Selected") {
                applyGrouping(groups: groups, refs: selection.boxes.flatMap { $0.group?.refs ?? [$0.ref] })
            }
            .buttonStyle(.borderedProminent)
            .disabled(selection.boxes.count < 2)
            .accessibilityIdentifier("groupSelected-\(pageIndex)")
        }
        .font(.maBodySM)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(MAColor.surface)
    }

    private func applyGrouping(groups: [ScoreBoxGroup], refs: [String] = []) {
        guard let index = selection.pageIndex else { return }
        var layout = draft[index] ?? .init()
        for group in groups {
            layout.ungroup(group)
        }
        if !refs.isEmpty {
            layout.groups.append(refs)
        }
        draft[index] = layout
        selection = .init()
    }

    private var modePicker: some View {
        Picker("Edit mode", selection: $mode) {
            ForEach(ToolMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 220)
    }

    private var instructions: some View {
        Group {
            if overlapsAnotherBox {
                Text("Choose a spot clear of the other boxes.")
                    .foregroundStyle(MAColor.error)
            } else {
                Text(mode == .move ? "Drag a box to move it." : "Select boxes to group or split them.")
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
        }
        .font(.maBodySM)
    }
}

private struct ScoreBoxZoomControls: View {
    let zoomState: ScoreBoxZoomState

    var body: some View {
        HStack(spacing: 6) {
            Button {
                zoomState.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .disabled(zoomState.zoom <= 1.01)
            .accessibilityLabel("Zoom out")

            Text("\(Int((zoomState.zoom * 100).rounded()))%")
                .font(.maCaption.monospacedDigit())
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 44)

            Button {
                zoomState.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .disabled(zoomState.zoom >= 3.99)
            .accessibilityLabel("Zoom in")
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(MAColor.primary)
        .buttonStyle(.plain)
    }
}

/// Native `UIScrollView` pinch-to-zoom container for `ScoreBoxPagesEditor`.
/// SwiftUI's `ScrollView` + `MagnifyGesture` drops two-finger pinches on iPadOS;
/// hosting the page stack inside a zooming `UIScrollView` gives native
/// pinch-to-zoom, panning, and momentum while keeping box drags immediate.
private struct ScoreBoxZoomScroller<Content: View>: UIViewControllerRepresentable {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let zoomState: ScoreBoxZoomState
    let viewportWidth: CGFloat
    let layoutSignature: Int
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> ScoreBoxZoomContainerVC {
        let vc = ScoreBoxZoomContainerVC()
        vc.reduceMotion = reduceMotion
        vc.zoomState = zoomState
        zoomState.scroller = vc
        return vc
    }

    func updateUIViewController(_ vc: ScoreBoxZoomContainerVC, context: Context) {
        vc.reduceMotion = reduceMotion
        vc.zoomState = zoomState
        zoomState.scroller = vc
        vc.setContent(
            AnyView(content()),
            viewportWidth: viewportWidth,
            layoutSignature: layoutSignature
        )
    }
}

private final class ScoreBoxZoomContainerVC: UIViewController, UIScrollViewDelegate {
    var reduceMotion = false
    weak var zoomState: ScoreBoxZoomState?

    private var scrollView: UIScrollView!
    private var hosting: UIHostingController<AnyView>?
    private var lastViewportWidth: CGFloat = 0
    private var lastLayoutSignature: Int?
    private var needsSizeUpdate = true

    override func loadView() {
        scrollView = UIScrollView()
        scrollView.backgroundColor = .clear
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.accessibilityIdentifier = "scoreBoxPages"
        scrollView.delegate = self
        view = scrollView
    }

    func setContent(_ content: AnyView, viewportWidth: CGFloat, layoutSignature: Int) {
        if let hosting {
            hosting.rootView = content
        } else {
            let hosting = UIHostingController(rootView: content)
            hosting.view.backgroundColor = .clear
            hosting.safeAreaRegions = []
            addChild(hosting)
            scrollView.addSubview(hosting.view)
            hosting.didMove(toParent: self)
            self.hosting = hosting
        }

        if abs(viewportWidth - lastViewportWidth) > 0.5 || layoutSignature != lastLayoutSignature {
            lastViewportWidth = viewportWidth
            lastLayoutSignature = layoutSignature
            needsSizeUpdate = true
            view.setNeedsLayout()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let hosting, lastViewportWidth > 1 else { return }
        if needsSizeUpdate {
            needsSizeUpdate = false
            let measured = hosting.sizeThatFits(
                in: CGSize(width: lastViewportWidth, height: .greatestFiniteMagnitude)
            )
            let baseSize = CGSize(
                width: max(lastViewportWidth, ceil(measured.width)),
                height: max(ceil(measured.height), 1)
            )
            let zoom = scrollView.zoomScale
            hosting.view.bounds = CGRect(origin: .zero, size: baseSize)
            hosting.view.center = CGPoint(
                x: baseSize.width * zoom / 2,
                y: baseSize.height * zoom / 2
            )
            scrollView.contentSize = CGSize(
                width: baseSize.width * zoom,
                height: baseSize.height * zoom
            )
        }
        centerContent()
    }

    private func centerContent() {
        guard let contentView = hosting?.view else { return }
        let insetH = max((scrollView.bounds.width - contentView.frame.width) / 2, 0)
        let insetBottom = max(scrollView.bounds.height - contentView.frame.height, 0)
        let inset = UIEdgeInsets(top: 0, left: insetH, bottom: insetBottom, right: insetH)
        if scrollView.contentInset != inset {
            scrollView.contentInset = inset
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        hosting?.view
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        if let zoomState, abs(zoomState.zoom - scrollView.zoomScale) > 0.005 {
            zoomState.zoom = scrollView.zoomScale
        }
    }

    func zoomBy(factor: CGFloat) {
        let current = scrollView.zoomScale
        let next = min(max(current * factor, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        guard abs(next - current) > 0.01 else { return }
        let ratio = next / current
        let centerX = (scrollView.contentOffset.x + scrollView.bounds.midX) * ratio - scrollView.bounds.midX
        let centerY = (scrollView.contentOffset.y + scrollView.bounds.midY) * ratio - scrollView.bounds.midY
        let duration = reduceMotion ? 0 : 0.25
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
            self.scrollView.zoomScale = next
            self.scrollView.contentOffset = CGPoint(x: centerX, y: centerY)
        }
    }
}

private struct ScoreBoxSelection {
    struct Box {
        let ref: String
        let group: ScoreBoxGroup?
    }

    var pageIndex: Int?
    var boxes: [Box] = []

    mutating func toggle(_ box: Box, on page: Int) {
        if pageIndex != page {
            boxes = []
        }
        if let index = boxes.firstIndex(where: { $0.ref == box.ref }) {
            boxes.remove(at: index)
        } else {
            boxes.append(box)
        }
        pageIndex = boxes.isEmpty ? nil : page
    }
}

private struct ScoreBoxPageCanvas: View {
    let review: ReviewPage
    let pageWidth: CGFloat
    let multipleChoiceRefs: Set<String>
    let totalField: CGRect?
    let grouping: Bool
    @Binding var selection: ScoreBoxSelection
    @Binding var overlapsAnotherBox: Bool
    @Binding var customization: ScoreBoxCustomization

    @State private var image: UIImage?
    @State private var blocks: [OCRTextBlock] = []
    @State private var isLoading = true
    @GestureState private var drag: BoxDrag?

    private struct BoxDrag {
        let ref: String
        let translation: CGSize
    }

    private var page: SubmissionPage { review.page }
    private var aspect: CGFloat { max(page.height, 1) / max(page.width, 1) }

    private var showsTotal: Bool { page.pageIndex == 0 }

    private var currentLayout: ScoreBoxColumn.Layout {
        ScoreBoxColumn.layout(
            results: review.results,
            blocks: blocks,
            pageAspect: aspect,
            multipleChoiceRefs: multipleChoiceRefs,
            customization: customization
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            controlRow
            pageSurface(size: CGSize(width: pageWidth, height: pageWidth * aspect), layout: currentLayout)
        }
        .frame(width: pageWidth)
        .task { await load() }
    }

    private var controlRow: some View {
        HStack(spacing: 12) {
            Text("Page \(page.pageIndex + 1)")
                .font(.maCaption.monospacedDigit())
                .foregroundStyle(MAColor.onSurfaceVariant)
                .accessibilityAddTraits(.isHeader)

            Button("Reset Page") {
                customization = .init()
                if selection.pageIndex == page.pageIndex {
                    selection = .init()
                }
                overlapsAnotherBox = false
            }
            .font(.maBodySM.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(MAColor.primary)
            .disabled(customization.isEmpty)
            .accessibilityIdentifier("resetPage-\(page.pageIndex)")

            if review.results.isEmpty {
                Text("This page has no score boxes yet.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private func pageSurface(size: CGSize, layout: ScoreBoxColumn.Layout) -> some View {
        ZStack {
            if let image {
                paper(image, size: size, layout: layout)
            } else if isLoading {
                ProgressView("Loading page")
            } else {
                ContentUnavailableView("Page Preview Unavailable", systemImage: "photo")
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .background(MAColor.surfaceLowest)
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.paperEdge, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
    }

    // MARK: The page

    private func paper(_ image: UIImage, size: CGSize, layout: ScoreBoxColumn.Layout) -> some View {
        let groups = Dictionary(uniqueKeysWithValues: layout.groups.map { ($0.positionKey, $0) })
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .accessibilityHidden(true)

            PageInkPreview(page: page, logicalSize: CGSize(width: page.width, height: page.height))
                .scaleEffect(size.width / max(page.width, 1), anchor: .topLeading)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .accessibilityHidden(true)

            ForEach(layout.boxes, id: \.questionRef) { box in
                let group = groups[box.questionRef]
                let label = group?.label ?? QuestionRef.display(box.questionRef)
                let moving = drag?.ref == box.questionRef
                let displayed = moving && !grouping
                    ? displaced(box, by: drag?.translation ?? .zero, size: size)
                    : box
                let frame = displayed.frame(pageWidth: size.width, pageHeight: size.height)
                let selected = selection.pageIndex == page.pageIndex
                    && selection.boxes.contains { $0.ref == box.questionRef }
                let tint = selected || moving ? MAColor.primary : MAInk.pen
                // The rubric's own face and size, so a ref reads the same
                // wherever the teacher is looking at it.
                let face = Text(label)
                    .font(.maScore(14))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(2)
                    .frame(width: frame.width, height: frame.height)
                    .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(tint, lineWidth: 2)
                    }
                    .foregroundStyle(tint)
                    .contentShape(Rectangle())
                    .accessibilityLabel(group == nil ? "Question \(label)" : "Group \(label)")
                Group {
                    if grouping {
                        Button {
                            selection.toggle(.init(ref: box.questionRef, group: group), on: page.pageIndex)
                        } label: { face }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    } else {
                        face
                            // Keep box moves separate from document scrolling.
                            .highPriorityGesture(
                                moveGesture(box, group: group, size: size, boxes: layout.boxes)
                            )
                            .accessibilityAction(named: Text("Move left")) {
                                nudge(box, group, dx: -0.025, dy: 0, boxes: layout.boxes)
                            }
                            .accessibilityAction(named: Text("Move right")) {
                                nudge(box, group, dx: 0.025, dy: 0, boxes: layout.boxes)
                            }
                            .accessibilityAction(named: Text("Move up")) {
                                nudge(box, group, dx: 0, dy: -0.025, boxes: layout.boxes)
                            }
                            .accessibilityAction(named: Text("Move down")) {
                                nudge(box, group, dx: 0, dy: 0.025, boxes: layout.boxes)
                            }
                    }
                }
                .accessibilityIdentifier("layoutBox-\(box.questionRef)")
                .position(x: frame.midX, y: frame.midY)
                .zIndex(moving ? 1 : 0)
            }

            if showsTotal {
                totalChip(size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "scoreBoxLayoutPage")
        .clipped()
    }

    /// The paper's full score, draggable like any other box. It starts where
    /// the paper prints its own marks field, and falls back to the top-right
    /// corner: the same two places PaperTotal uses on the canvas and the PDF.
    private func totalChip(size: CGSize) -> some View {
        let base = customization.totalFrame ?? defaultTotalFrame
        let rect = CGRect(
            x: base.minX * size.width,
            y: base.minY * size.height,
            width: base.width * size.width,
            height: base.height * size.height
        )
        let moving = drag?.ref == Self.totalRef
        let shown = moving
            ? rect.offsetBy(
                dx: drag?.translation.width ?? 0,
                dy: drag?.translation.height ?? 0
            )
            : rect
        return Text("Total")
            .font(.maScore(14))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(2)
            .frame(width: max(shown.width, 40), height: max(shown.height, 22))
            .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(MAColor.primary, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
            }
            .foregroundStyle(MAColor.primary)
            .contentShape(Rectangle())
            .position(x: shown.midX, y: shown.midY)
            .zIndex(moving ? 2 : 1)
            .highPriorityGesture(totalGesture(size: size))
            .accessibilityLabel("Full score")
            .accessibilityIdentifier("layoutBox-total")
            .accessibilityAction(named: Text("Move left")) { nudgeTotal(dx: -0.02, dy: 0) }
            .accessibilityAction(named: Text("Move right")) { nudgeTotal(dx: 0.02, dy: 0) }
            .accessibilityAction(named: Text("Move up")) { nudgeTotal(dx: 0, dy: -0.02) }
            .accessibilityAction(named: Text("Move down")) { nudgeTotal(dx: 0, dy: 0.02) }
    }

    private static let totalRef = "__total"

    /// The paper's printed field when it has one, the top-right corner when it
    /// does not: the placement the canvas already used before it could move.
    private var defaultTotalFrame: CGRect {
        if let totalField { return totalField }
        return CGRect(x: 0.70, y: 0.02, width: 0.26, height: 0.045)
    }

    private func totalGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("scoreBoxLayoutPage"))
            .updating($drag) { value, drag, _ in
                drag = BoxDrag(ref: Self.totalRef, translation: value.translation)
            }
            .onEnded { value in
                let base = customization.totalFrame ?? defaultTotalFrame
                placeTotal(
                    center: CGPoint(
                        x: base.midX + value.translation.width / max(size.width, 1),
                        y: base.midY + value.translation.height / max(size.height, 1)
                    ),
                    size: base.size
                )
            }
    }

    private func nudgeTotal(dx: CGFloat, dy: CGFloat) {
        let base = customization.totalFrame ?? defaultTotalFrame
        placeTotal(center: CGPoint(x: base.midX + dx, y: base.midY + dy), size: base.size)
    }

    private func placeTotal(center: CGPoint, size: CGSize) {
        let x = min(max(center.x - size.width / 2, 0), max(1 - size.width, 0))
        let y = min(max(center.y - size.height / 2, 0), max(1 - size.height, 0))
        customization.totalFrame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        overlapsAnotherBox = false
    }

    // MARK: Loading

    private func load() async {
        let image = await PDFProcessingService.shared.pageImage(
            relativePath: page.imageRelativePath,
            maxPixelSize: PDFProcessingService.storedLongEdge
        )
        let blocks = await PageOCRStore.shared.blocks(for: page)
        guard !Task.isCancelled else { return }
        self.blocks = blocks
        self.image = image
        isLoading = false
    }

    // MARK: Moving and grouping

    private func moveGesture(
        _ box: ScoreBox,
        group: ScoreBoxGroup?,
        size: CGSize,
        boxes: [ScoreBox]
    ) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("scoreBoxLayoutPage"))
            .updating($drag) { value, drag, _ in
                drag = BoxDrag(ref: box.questionRef, translation: value.translation)
            }
            .onEnded { value in
                let destination = displaced(box, by: value.translation, size: size)
                commitMove(destination, group: group, boxes: boxes)
            }
    }

    private func displaced(_ box: ScoreBox, by translation: CGSize, size: CGSize) -> ScoreBox {
        ScoreBoxColumn.moved(box, to: CGPoint(
            x: box.rect.midX + translation.width / max(size.width, 1),
            y: box.rect.midY + translation.height / max(size.height, 1)
        ))
    }

    private func nudge(
        _ box: ScoreBox,
        _ group: ScoreBoxGroup?,
        dx: CGFloat,
        dy: CGFloat,
        boxes: [ScoreBox]
    ) {
        let destination = ScoreBoxColumn.moved(
            box,
            to: CGPoint(x: box.rect.midX + dx, y: box.rect.midY + dy)
        )
        commitMove(destination, group: group, boxes: boxes)
    }

    private func commitMove(_ box: ScoreBox, group: ScoreBoxGroup?, boxes: [ScoreBox]) {
        overlapsAnotherBox = boxes.contains { $0.questionRef != box.questionRef && $0.rect.intersects(box.rect) }
        guard !overlapsAnotherBox else { return }
        if let group {
            // Fix the membership as well so the moved group follows the class layout.
            if !customization.groups.contains(where: { Set($0) == Set(group.refs) }) {
                customization.groups.append(group.refs)
            }
            customization.groupFrames[group.positionKey] = box.rect
        } else {
            customization.questionFrames[box.questionRef] = box.rect
        }
    }
}

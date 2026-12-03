import Observation
import PDFKit
import PencilKit
import SwiftData
import SwiftUI

/// How the workspace was opened.
enum WorkspaceEntry {
    /// Follow the assignment's marking order (the student grid's default).
    case automatic
    /// One student's whole paper — the Full Paper card.
    case wholePaper
    /// The class-wide question feed, optionally landing on a section.
    case questionFeed(questionRef: String?)
}

/// The marking workspace: student switcher on top, continuous vertical pages,
/// floating tool strip (ink + bookmark tool), AI suggestion ink that the
/// teacher settles by writing in its score box, and the reference drawer.
/// Students swap in place — no navigation stack growth.
struct MarkingWorkspaceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext

    let assignment: Assignment
    let startSubmission: Submission
    /// Optional page to scroll to on open (bookmark jump from the assignment screen).
    var focusPage: Int?
    /// Which marking surface to open. The assignment screen's own cards pick
    /// this explicitly; a student card leaves it to the assignment's setting.
    var entry: WorkspaceEntry = .automatic

    // StateObject (not State) — the workspace must observe the controller's
    // published changes so the zoom scroller's pan recognizer flips between
    // scroll and ink modes when the tool changes.
    @StateObject private var controller = CanvasToolController()
    @State private var editingScoreBoxes = false
    @State private var drawerPresented = false
    /// How far the drawer is slid out of its slot. The drawer is a sibling of
    /// the paper, so a SwiftUI transition on it animates the paper's width
    /// too — and with it every ink overlay and score box, re-laid out on each
    /// frame of the slide. Instead the drawer is inserted already off-screen:
    /// the paper re-fits once, and only this offset is animated.
    @State private var drawerSlide: CGFloat = 0
    /// Guards the delayed removal against a close-then-reopen.
    @State private var drawerGeneration = 0
    /// Width of the left-hand reference sidebar; the drag handle changes it
    /// and the paper takes whatever is left.
    @State private var drawerWidth: CGFloat = 380
    @State private var drawerDragBase: CGFloat?
    @State private var selectedStudentID: UUID?
    /// The section the question feed is showing — drives the toolbar and the
    /// sidebar's class-wide mark list.
    @State private var feedRef: String?
    /// A pending scroll+flash request for the feed.
    @State private var feedJump: FeedJump?
    /// The mark whose reasoning the sidebar should open and scroll to.
    @State private var sidebarFocus: SidebarFocus?
    @State private var sidebarFocusToken = 0
    /// Which mark a sidebar jump landed on, and the counter that flashes it.
    @State private var flashedMarkID: UUID?
    @State private var flashToken = 0
    @State private var switchDirection: Edge = .trailing
    /// The scroll view reports its viewport at frame rate while pinching and
    /// panning. That state lives in its own observable object so only the
    /// rail — the one view that reads it — re-evaluates, instead of the whole
    /// workspace (and with it the hosted page stack) on every tick.
    @State private var viewport = PageViewportState()
    /// Feed magnification: the answer crops and their marks grow, the rest of
    /// the feed keeps its own scroll.
    @State private var feedZoom: CGFloat = 1
    /// Bumped whenever bookmarks change — relationship-array mutations don't
    /// reliably invalidate Observation, so the re-host is driven explicitly.
    @State private var bookmarkEpoch = 0
    /// Written marks arrive in bursts (one per score box). Their reconcile,
    /// save and Drive schedule are coalesced rather than run per box.
    @State private var pendingRefreshes: [UUID: Submission] = [:]
    @State private var refreshFlush: DispatchWorkItem?
    /// The bookmark whose note composer is open — set the moment a highlight
    /// is drawn (leave a note right away) and from the overlay's note chip.
    @State private var noteBookmark: BookmarkRect?
    /// Submissions already re-anchored this session — the repair is
    /// idempotent, but skipping the OCR reload keeps re-appears free.
    @State private var reanchoredSubmissions: Set<UUID> = []
    /// Ink is persisted on its own slow clock. A stroke is not a decision, so
    /// it must not drag a status re-check and a PDF re-render behind it.
    @State private var inkSaveWorkItem: DispatchWorkItem?

    private var students: [Submission] {
        assignment.submissions.sorted {
            $0.studentName.compare($1.studentName, options: .caseInsensitive, locale: nil) == .orderedAscending
        }
    }

    private var current: Submission {
        guard !feedsQuestions, let selectedStudentID else { return startSubmission }
        return assignment.submissions.first { $0.id == selectedStudentID } ?? startSubmission
    }

    private var studentIndex: Int {
        students.firstIndex { $0.id == (selectedStudentID ?? startSubmission.id) } ?? 0
    }

    private var neighboringPagePaths: [String] {
        guard !feedsQuestions else { return [] }
        let students = students
        guard let index = students.firstIndex(where: { $0.id == current.id }) else { return [] }
        return [index - 1, index + 1].compactMap { neighbor in
            guard students.indices.contains(neighbor) else { return nil }
            return students[neighbor].pages.min { $0.pageIndex < $1.pageIndex }?.imageRelativePath
        }
    }

    /// 1-based position and total for the student counter.
    private var studentPosition: Int { studentIndex + 1 }

    private var studentCount: Int { students.count }

    private var pages: [SubmissionPage] {
        current.pages.sorted { $0.pageIndex < $1.pageIndex }
    }

    /// Whole-paper review, or the class-wide question feed.
    private var feedsQuestions: Bool {
        switch entry {
        case .automatic: return assignment.markingMode == .perQuestion
        case .wholePaper: return false
        case .questionFeed: return true
        }
    }

    /// The section the feed is on — the toolbar and sidebar read it.
    private var feedSpec: QuestionSpec? {
        guard let feedRef else { return sortedSpecs.first }
        return sortedSpecs.first { $0.questionRef == feedRef } ?? sortedSpecs.first
    }

    /// 0-based position of the visible section, for the toolbar's pager.
    private var feedIndex: Int {
        guard let spec = feedSpec,
              let index = sortedSpecs.firstIndex(where: { $0.id == spec.id })
        else { return 0 }
        return index
    }

    /// What the whole-paper canvas shows.
    private var reviewPages: [ReviewPage] {
        let layouts = assignment.scoreBoxLayouts
        let resultsByPage = Dictionary(grouping: current.results, by: \.pageIndex)
        let bookmarksByPage = Dictionary(grouping: current.bookmarks, by: \.pageIndex)
        return pages.map { page in
            ReviewPage(
                page: page,
                results: resultsByPage[page.pageIndex] ?? [],
                bookmarks: bookmarksByPage[page.pageIndex] ?? [],
                scoreBoxCustomization: layouts[page.pageIndex] ?? .init(),
                flashMarkID: flashedMarkID,
                flashToken: flashToken
            )
        }
    }

    /// Read in body so bookmark inserts/updates invalidate the workspace and
    /// the hosted page stack re-hosts with the new overlays.
    private var sortedBookmarks: [BookmarkRect] {
        current.bookmarks.sorted { $0.pageIndex < $1.pageIndex }
    }

    /// The AI's marks in reading order — the sidebar jumps question to
    /// question through these.
    private var sortedSpecs: [QuestionSpec] {
        assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
    }

    private var sortedResults: [QuestionResult] {
        current.results.sorted {
            if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
            return $0.questionRef.localizedStandardCompare($1.questionRef) == .orderedAscending
        }
    }

    private var confirmedTotal: Double {
        current.results
            .filter(\.hasDecidedMark)
            .map(\.finalMark)
            .reduce(0, +)
    }

    private var suggestedCount: Int {
        if feedsQuestions {
            guard let ref = feedSpec?.questionRef else { return 0 }
            return students.reduce(0) { total, student in
                total + student.results.filter { $0.questionRef == ref && $0.state == .suggested }.count
            }
        }
        return current.results.filter { $0.state == .suggested }.count
    }

    var body: some View {
        let nearbyPages = neighboringPagePaths
        GeometryReader { geo in
            // The drawer is pinned to the leading edge; the paper takes the
            // rest. Both are anchored, so neither can be pushed past the
            // screen edge by the other.
            // The drawer is pinned to the leading edge and the paper takes the
            // rest, as it always did. Only the drawer's own appearance is
            // animated: the paper re-fits once, in a single pass, because a
            // width animated frame by frame re-lays out the whole page stack.
            let sidebarSpace = drawerPresented ? drawerWidth + Self.resizeHandleWidth : 0
            HStack(spacing: 0) {
                if drawerPresented {
                    HStack(spacing: 0) {
                        ReferenceSidebar(
                            results: sidebarResults,
                            specs: sortedSpecs,
                            bookmarks: sidebarBookmarks,
                            schemeURL: schemeURL,
                            questionContext: feedsQuestions ? feedContext : nil,
                            focus: sidebarFocus,
                            onJump: { result in
                                jump(to: result)
                            },
                            onJumpToBookmark: { bookmark in
                                if feedsQuestions {
                                    jumpToStudent(bookmark.submission, markID: nil)
                                } else {
                                    controller.pageCommands?.scrollToBookmark(bookmark)
                                }
                            },
                            onClose: { setDrawer(false) }
                        )
                        .frame(width: drawerWidth)

                        resizeHandle(maxWidth: geo.size.width)
                    }
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: drawerSlide)
                    .opacity(drawerOpacity)
                }

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top) {
                        // Both screens take ink. The feed hides the page pager
                        // and zoom because it has neither.
                        toolStrip(available: max(geo.size.width - sidebarSpace - 24, 320))
                    }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(MAColor.surfaceLow)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if feedsQuestions {
                    feedSwitcher
                } else {
                    studentSwitcher
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    if !feedsQuestions, isFullyDecided {
                        scorePill
                    }
                    if suggestedCount > 0 {
                        suggestionPill
                    }
                    if !feedsQuestions {
                        Button {
                            editingScoreBoxes = true
                        } label: {
                            Label("Edit Boxes", systemImage: "rectangle.dashed")
                        }
                        .disabled(current.results.isEmpty || pages.isEmpty)
                        .accessibilityIdentifier("editScoreBoxes")
                    }
                    referenceButton
                }
            }
        }
        .task(id: nearbyPages, priority: .utility) {
            for path in nearbyPages {
                guard !Task.isCancelled else { return }
                _ = await PDFProcessingService.shared.pageImage(
                    relativePath: path, maxPixelSize: PDFProcessingService.storedLongEdge, priority: .utility
                )
            }
        }
        // An overlay, not a cover: a second fullScreenCover presented from
        // inside the canvas cover takes the canvas down with it. It still fills
        // the screen, and the canvas keeps its place underneath.
        .overlay {
            if editingScoreBoxes {
                MarkingSetupView(
                    assignment: assignment,
                    pages: reviewPages,
                    initialPane: .boxes,
                    onSaveLayouts: saveScoreBoxLayouts,
                    onClose: { editingScoreBoxes = false }
                )
                .background(MAColor.surface.ignoresSafeArea())
                .transition(.opacity)
            }
        }
        .sheet(
            item: $noteBookmark,
            onDismiss: {
                // Re-host so overlays pick up the (possibly new) note badge.
                bookmarkEpoch += 1
                // The note binds live — persist whatever was typed and let
                // the detail screen's bookmark rows see it.
                try? modelContext.save()
                NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
                BookmarkPDFSyncService.shared.schedule(for: assignment)
            }
        ) { bookmark in
            BookmarkNoteSheet(bookmark: bookmark)
        }
        .onChange(of: current.id) { _, _ in
            // A fresh student opens a fresh scroller.
            viewport.visiblePage = 0
            viewport.zoomPercent = 100
            reanchorCurrent()
        }
        .onAppear {
            if case let .questionFeed(ref) = entry {
                feedRef = ref ?? sortedSpecs.first?.questionRef
            } else {
                feedRef = feedRef ?? sortedSpecs.first?.questionRef
            }
            // Refs are read by the paper, the crop layout and the region
            // cache alike; folding stray symbols once on entry keeps all
            // three answering to the same key.
            if QuestionRefRepair.repairSymbols(assignment) {
                try? modelContext.save()
            }
            if !feedsQuestions { reanchorCurrent() }
        }
        .onDisappear {
            // Anything still coalesced must land before the paper closes.
            flushPendingRefreshes()
            MarkedPDFSyncService.shared.flush(for: current, assignment: assignment)
            BookmarkPDFSyncService.shared.flush(for: assignment)
        }
    }

    // MARK: Top bar pieces

    /// One stepper: ‹ label / title · position ›.
    ///
    /// `compact` drops the wordy label and keeps just the chevron — the
    /// question feed's bar has to stay narrow next to the score pill.
    private func stepperCapsule<Center: View>(
        previousLabel: String,
        nextLabel: String,
        previousID: String,
        nextID: String,
        previousEnabled: Bool,
        nextEnabled: Bool,
        compact: Bool = false,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        @ViewBuilder center: () -> Center
    ) -> some View {
        HStack(spacing: 4) {
            Button(action: onPrevious) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                    if !compact {
                        Text(previousLabel)
                            .font(.maLabelSM)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(previousEnabled ? MAColor.onSurface : MAColor.outline)
                .padding(.horizontal, compact ? 7 : 10)
                .frame(height: 30)
                .contentShape(Rectangle())
                .fixedSize()
            }
            .disabled(!previousEnabled)
            .accessibilityLabel(previousLabel)
            .accessibilityIdentifier(previousID)

            center()
                .frame(minWidth: compact ? 64 : 110, maxWidth: compact ? 120 : 160)

            Button(action: onNext) {
                HStack(spacing: 4) {
                    if !compact {
                        Text(nextLabel)
                            .font(.maLabelSM)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(nextEnabled ? MAColor.onSurface : MAColor.outline)
                .padding(.horizontal, compact ? 7 : 10)
                .frame(height: 30)
                .contentShape(Rectangle())
                .fixedSize()
            }
            .disabled(!nextEnabled)
            .accessibilityLabel(nextLabel)
            .accessibilityIdentifier(nextID)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.hairline, lineWidth: 0.5)
        }
        .shadow(color: MAShadow.tint.opacity(0.1), radius: 8, x: 0, y: 3)
    }

    private var studentSwitcher: some View {
        stepperCapsule(
            previousLabel: "Previous Student",
            nextLabel: "Next Student",
            previousID: "studentPrev",
            nextID: "studentNext",
            previousEnabled: studentPosition > 1,
            nextEnabled: studentPosition < studentCount,
            onPrevious: { moveStudent(-1) },
            onNext: { moveStudent(1) }
        ) {
            VStack(spacing: 1) {
                Text(current.studentName)
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Text("\(studentPosition) of \(studentCount)")
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
        }
    }

    /// The feed's bar: which section is on screen, and Previous/Next to walk
    /// the paper one question at a time without scrolling back to the chips.
    private var feedSwitcher: some View {
        let index = feedSpec.flatMap { spec in
            sortedSpecs.firstIndex { $0.id == spec.id }
        } ?? 0
        return stepperCapsule(
            previousLabel: "Previous Question",
            nextLabel: "Next Question",
            previousID: "questionPrev",
            nextID: "questionNext",
            previousEnabled: index > 0,
            nextEnabled: index < sortedSpecs.count - 1,
            compact: true,
            onPrevious: { moveFeed(-1) },
            onNext: { moveFeed(1) }
        ) {
            VStack(spacing: 1) {
                Text(feedSpec?.questionRef ?? "—")
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Text("Q \(index + 1) of \(max(sortedSpecs.count, 1))")
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .accessibilityIdentifier("questionCounter")
            }
        }
    }

    /// A paper is finished when every question on it has a decision — tick,
    /// cross or written score. Until then the score is still moving, so it
    /// stays out of the teacher's way.
    private var isFullyDecided: Bool {
        guard !current.results.isEmpty else { return false }
        return current.results.allSatisfy { $0.state != .suggested }
    }

    private var scorePill: some View {
        HStack(spacing: 5) {
            // The red tick is the "done" mark: it only appears with the
            // finished score.
            Image(systemName: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MAInk.pen)
            Text(Format.score(confirmedTotal, max: assignment.maxTotal))
                .font(.maScore(15))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(MASpring.resolved(.snap, reduceMotion: false), value: confirmedTotal)
                .foregroundStyle(MAColor.primary)
            Text("(Completed)")
                .font(.maCaption.weight(.semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Score \(Format.score(confirmedTotal, max: assignment.maxTotal)), completed"
        )
        .accessibilityIdentifier("scorePill")
    }

    /// How many marks are still the AI's proposal. Tapping it opens the
    /// reference drawer, which lists them: nothing here decides a mark, the
    /// teacher settles one by writing in its score box.
    private var suggestionPill: some View {
        Button {
            setDrawer(!drawerPresented)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.bold))
                Text("\(suggestedCount)")
                    .font(.maScore(13).monospacedDigit())
                Text("Review")
                    .font(.maLabelSM)
            }
            .foregroundStyle(MAColor.onPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                LinearGradient(
                    colors: [MAInk.ai, MAInk.ai.opacity(0.75)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .shadow(color: MAColor.primary.opacity(0.2), radius: 6, x: 0, y: 2)
        }
        .accessibilityLabel("\(suggestedCount) AI suggestions; open actions")
        .accessibilityIdentifier("suggestionPill")
    }

    private var referenceButton: some View {
        Button {
            setDrawer(!drawerPresented)
        } label: {
            Image(systemName: "sidebar.left")
                .font(.body.weight(.medium))
                .foregroundStyle(drawerPresented ? MAColor.primary : MAColor.onSurfaceVariant)
                .frame(width: 34, height: 34)
                .background(
                    drawerPresented ? MAColor.secondaryContainer : MAColor.surfaceContainer,
                    in: Circle()
                )
        }
        .accessibilityLabel(drawerPresented ? "Hide Reference Sidebar" : "Show Reference Sidebar")
        .accessibilityIdentifier("referenceToggle")
    }

    // MARK: Reference sidebar

    /// Drag handle between the sidebar and the paper. Dragging right widens
    /// the sidebar (and shrinks the paper), dragging left gives it back.
    ///
    /// The drag itself is a UIKit pan (`ResizeHandleSurface`): a SwiftUI
    /// drag restarted its translation whenever the width change re-rendered
    /// the handle, so the divider moved at about half the finger's distance.
    /// The paper debounces its own reflow, so the drag never re-renders a
    /// page mid-gesture.
    /// Width of the grab strip between paper and drawer.
    private static let resizeHandleWidth: CGFloat = 24

    /// Fades with the slide, so the drawer comes in through the paper rather
    /// than appearing as a hard edge.
    private var drawerOpacity: CGFloat {
        let distance = drawerWidth + Self.resizeHandleWidth
        guard distance > 1 else { return 1 }
        return min(max(1 + drawerSlide / distance, 0), 1)
    }

    /// Opens and closes the drawer with a slide that costs one layout pass.
    ///
    /// The insertion re-fits the paper immediately (no animation), then the
    /// drawer slides in over the next ~0.25 s. Animating the insertion instead
    /// — the old `.transition` — is what made this feel heavy: the page stack
    /// re-laid out on every frame.
    private func setDrawer(_ open: Bool) {
        guard open != drawerPresented else { return }
        let distance = drawerWidth + Self.resizeHandleWidth
        drawerGeneration += 1
        let generation = drawerGeneration

        guard !reduceMotion else {
            drawerPresented = open
            drawerSlide = 0
            return
        }

        if open {
            drawerSlide = -distance
            drawerPresented = true
            // The insertion has to land off-screen before the slide begins,
            // so the animation belongs to the next pass of the run loop.
            DispatchQueue.main.async {
                guard generation == drawerGeneration else { return }
                withAnimation(.easeOut(duration: 0.26)) { drawerSlide = 0 }
            }
        } else {
            withAnimation(.easeIn(duration: 0.2)) { drawerSlide = -distance }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard generation == drawerGeneration else { return }
                drawerPresented = false
                drawerSlide = 0
            }
        }
    }

    private func resizeHandle(maxWidth: CGFloat) -> some View {
        // Never let the drawer eat the canvas: cap it at 720, and leave at
        // least 320 for the paper.
        let ceiling = min(720, max(280, maxWidth - 320 - Self.resizeHandleWidth))
        return ResizeHandleSurface(
            onBegan: { drawerDragBase = drawerWidth },
            onChanged: { translationX in
                let base = drawerDragBase ?? drawerWidth
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    drawerWidth = min(max(base + translationX, 280), ceiling)
                }
            },
            onEnded: { drawerDragBase = nil }
        )
        .frame(width: Self.resizeHandleWidth)
        .overlay {
            Capsule()
                .fill(MAColor.outlineVariant.opacity(0.65))
                .frame(width: 4, height: 48)
                .allowsHitTesting(false)
        }
        .animation(nil, value: drawerWidth)
        .accessibilityLabel("Resize reference sidebar")
        .accessibilityValue("\(Int(drawerWidth)) points")
        .accessibilityIdentifier("referenceResizeHandle")
    }

    private var schemeURL: URL? {
        guard let path = assignment.schemeRelativePath, !path.isEmpty else { return nil }
        let url = FileStorageManager.shared.resolve(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Content + tools

    private var content: some View {
        Group {
            if feedsQuestions {
                if sortedSpecs.isEmpty {
                    EmptyStateView(
                        symbol: "list.number",
                        title: "No Rubric Yet",
                        message: "Extract or review the rubric first — question-by-question marking needs the question list."
                    )
                } else {
                    QuestionFeedView(
                        assignment: assignment,
                        students: students,
                        specs: sortedSpecs,
                        controller: controller,
                        zoom: $feedZoom,
                        currentRef: $feedRef,
                        jump: $feedJump,
                        bookmarkEpoch: bookmarkEpoch,
                        onStateChange: { submission in
                            refreshSubmissionStatus(for: submission)
                        },
                        onMarkMoved: { submission in
                            // A dragged mark is a decision made by hand: persist
                            // it and let the exported paper follow.
                            try? modelContext.save()
                            MarkedPDFSyncService.shared.schedule(for: submission, assignment: assignment)
                        },
                        onInkChanged: commitInk,
                        onShowReasoning: presentReasoning,
                        onCreateBookmark: createBookmark,
                        onDeleteBookmark: deleteBookmark,
                        onMoveBookmark: commitBookmark,
                        onEditNoteBookmark: { bookmark in
                            noteBookmark = bookmark
                        }
                    )
                }
            } else {
                paperContent
                    .id(current.id)
                    .transition(paperTransition)
                    .animation(.easeOut(duration: reduceMotion ? 0.16 : 0.22), value: current.id)
            }
        }
    }

    private var paperTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = switchDirection == .leading ? -24 : 24
        return .asymmetric(
            insertion: .offset(x: distance).combined(with: .opacity),
            removal: .opacity
        )
    }

    private var paperContent: some View {
        let pages = reviewPages
        let paperID = current.id
        return Group {
            if pages.isEmpty {
                EmptyStateView(
                    symbol: "photo.on.rectangle.angled",
                    title: "No Pages Rendered",
                    message: "This student's PDF has not been rasterised yet."
                )
            } else {
                PageZoomScroller(
                    pages: pages,
                    controller: controller,
                    bookmarkEpoch: bookmarkEpoch,
                    initialPageIndex: selectedStudentID == nil ? focusPage : nil,
                    onStateChange: { submission in
                        refreshSubmissionStatus(for: submission)
                    },
                    onInkChanged: commitInk,
                    // Bookmark model mutations live here — the hosted page
                    // stack can't reach the environment's model context.
                    onCreateBookmark: createBookmark,
                    onDeleteBookmark: deleteBookmark,
                    // Moving a highlight binds straight into the model while
                    // the finger is down; this fires once on release so the
                    // new position reaches disk (and the detail screen's
                    // bookmark rows) without a save on every frame.
                    onMoveBookmark: commitBookmark,
                    onEditNoteBookmark: { bookmark in
                        noteBookmark = bookmark
                    },
                    onShowReasoning: presentReasoning,
                    showsComments: assignment.showsMarkLabels,
                    showsAnswerAreas: assignment.showsAnswerAreas,
                    onVisiblePage: { page in
                        if (selectedStudentID ?? startSubmission.id) == paperID { viewport.visiblePage = page }
                    },
                    onZoomChange: { zoom in
                        if (selectedStudentID ?? startSubmission.id) == paperID { viewport.zoomPercent = zoom }
                    }
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .clipped()
    }

    private func toolStrip(available: CGFloat) -> some View {
        // The inset is proposed the whole screen even when the drawer takes a
        // third of it, so the rail is capped and pinned leading: centred on
        // the screen it would sit under the drawer, half of it unreachable.
        HStack(spacing: 0) {
            WorkspaceRail(
                controller: controller,
                viewport: viewport,
                feedsQuestions: feedsQuestions,
                pageCount: feedsQuestions ? max(sortedSpecs.count, 1) : max(current.pages.count, 1),
                feedIndex: feedIndex,
                feedZoom: $feedZoom,
                showsComments: assignment.showsMarkLabels,
                onToggleComments: toggleComments,
                showsAnswerAreas: assignment.showsAnswerAreas,
                onToggleAnswerAreas: toggleAnswerAreas,
                availableWidth: available,
                onGotoPage: { index in
                    if feedsQuestions {
                        jumpToFeedIndex(index)
                    } else {
                        controller.pageCommands?.scrollToPage(index)
                    }
                }
            )
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    /// The paper-level display switches. Persisted immediately, so they belong
    /// to this assignment rather than this session.
    private func toggleComments() {
        assignment.showsMarkLabels.toggle()
        try? modelContext.save()
    }

    private func toggleAnswerAreas() {
        assignment.showsAnswerAreas.toggle()
        try? modelContext.save()
    }

    // MARK: Bookmarks

    private func createBookmark(
        _ submission: Submission,
        _ pageIndex: Int,
        _ normalizedRect: CGRect
    ) {
        let bookmark = BookmarkRect(
            pageIndex: pageIndex,
            originX: normalizedRect.origin.x,
            originY: normalizedRect.origin.y,
            width: normalizedRect.width,
            height: normalizedRect.height
        )
        bookmark.submission = submission
        modelContext.insert(bookmark)
        bookmarkEpoch += 1
        // Autosave alone can lose this if the app is torn down before the
        // runloop idles — persist now.
        try? modelContext.save()
        NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
        BookmarkPDFSyncService.shared.schedule(for: assignment)
        MAHaptic.fire(.light)
        // The highlight is down — ask for its note immediately.
        noteBookmark = bookmark
    }

    private func deleteBookmark(_ bookmark: BookmarkRect) {
        modelContext.delete(bookmark)
        bookmarkEpoch += 1
        try? modelContext.save()
        NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
        BookmarkPDFSyncService.shared.schedule(for: assignment)
    }

    /// Moving a highlight binds straight into the model while the finger is
    /// down; this fires once on release so the new position reaches disk.
    private func commitBookmark(_ bookmark: BookmarkRect) {
        _ = bookmark
        try? modelContext.save()
        NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
        BookmarkPDFSyncService.shared.schedule(for: assignment)
    }

    private func jumpToFeedIndex(_ index: Int) {
        guard sortedSpecs.indices.contains(index) else { return }
        MAHaptic.fire(.light)
        feedJump = FeedJump(
            ref: sortedSpecs[index].questionRef,
            studentID: nil,
            markID: nil,
            token: (feedJump?.token ?? 0) + 1
        )
    }

    // MARK: Sidebar data

    /// In the feed the sidebar is a queue for the section on screen: every
    /// student's mark for this question, decision-first, so the teacher can
    /// work down it instead of hunting cards.
    private var sidebarResults: [QuestionResult] {
        guard feedsQuestions, let ref = feedSpec?.questionRef else { return sortedResults }
        return students
            .flatMap(\.results)
            .filter { $0.questionRef == ref }
            .sorted { lhs, rhs in
                let left = sidebarRank(lhs)
                let right = sidebarRank(rhs)
                if left != right { return left < right }
                let leftName = lhs.submission?.studentName ?? ""
                let rightName = rhs.submission?.studentName ?? ""
                return leftName.compare(rightName, options: .caseInsensitive, locale: nil) == .orderedAscending
            }
    }

    /// 0 = needs a decision, 1 = declined and still unmarked, 2 = confirmed,
    /// 3 = rejected. The order the teacher's attention should follow.
    private func sidebarRank(_ result: QuestionResult) -> Int {
        switch result.state {
        case .suggested: return 0
        case .rejected: return result.markedByHand ? 3 : 1
        case .confirmed: return 2
        }
    }

    private var feedContext: String? {
        guard feedsQuestions, let spec = feedSpec else { return nil }
        let decided = students.reduce(0) { total, student in
            let result = student.results.first { $0.questionRef == spec.questionRef }
            return total + (result?.hasDecidedMark == true ? 1 : 0)
        }
        return "\(spec.questionRef) · \(decided) of \(students.count) decided"
    }

    /// In the feed the Highlights tab lists the marks' own pages, so a
    /// highlight jump still has somewhere to land inside the section.
    private var sidebarBookmarks: [BookmarkRect] {
        guard feedsQuestions, let spec = feedSpec else { return sortedBookmarks }
        let pages = Set(students.compactMap { student -> Int? in
            let result = student.results.first { $0.questionRef == spec.questionRef }
            guard student.pages.contains(where: { $0.pageIndex == (result?.pageIndex ?? spec.blankPageIndex) })
            else { return nil }
            return result?.pageIndex ?? spec.blankPageIndex
        })
        return students
            .flatMap(\.bookmarks)
            .filter { pages.contains($0.pageIndex) }
            .sorted { lhs, rhs in
                let left = lhs.submission?.studentName ?? ""
                let right = rhs.submission?.studentName ?? ""
                if left != right {
                    return left.compare(right, options: .caseInsensitive, locale: nil) == .orderedAscending
                }
                return lhs.pageIndex < rhs.pageIndex
            }
    }

    // MARK: Navigation

    private func moveStudent(_ direction: Int) {
        let students = students
        guard let index = students.firstIndex(where: { $0.id == current.id }) else { return }
        let next = index + direction
        guard students.indices.contains(next) else { return }
        // Leaving this paper — push any debounced Drive upload now.
        MarkedPDFSyncService.shared.flush(for: current, assignment: assignment)
        switchDirection = direction < 0 ? .leading : .trailing
        controller.pageCommands = nil
        MAHaptic.fire(.light)
        selectedStudentID = students[next].id
    }

    /// Previous/Next in the feed: request a section jump and let the feed do
    /// the scrolling, so the chip rail and the sticky header stay in step.
    private func moveFeed(_ direction: Int) {
        guard let spec = feedSpec,
              let index = sortedSpecs.firstIndex(where: { $0.id == spec.id })
        else { return }
        let next = index + direction
        guard sortedSpecs.indices.contains(next) else { return }
        MAHaptic.fire(.light)
        feedJump = FeedJump(
            ref: sortedSpecs[next].questionRef,
            studentID: nil,
            markID: nil,
            token: (feedJump?.token ?? 0) + 1
        )
    }

    /// A sidebar mark tap. The feed scrolls to the student's card and flashes
    /// it; the paper canvas scrolls to the mark itself and flashes the ring.
    /// A score box was tapped: open the sidebar on that mark's reasoning.
    /// In the feed the sidebar lists one question across the class, so the
    /// feed first switches to the tapped box's question.
    private func presentReasoning(for result: QuestionResult) {
        MAHaptic.fire(.light)
        if feedsQuestions {
            feedRef = result.questionRef
        }
        setDrawer(true)
        sidebarFocusToken += 1
        sidebarFocus = SidebarFocus(resultID: result.id, token: sidebarFocusToken)
    }

    private func jump(to result: QuestionResult) {
        if feedsQuestions {
            jumpToStudent(result.submission, markID: result.id)
            return
        }
        controller.pageCommands?.scrollToQuestion(
            pageIndex: result.pageIndex,
            anchorY: result.anchorY
        )
        flashedMarkID = result.id
        flashToken += 1
    }

    private func jumpToStudent(_ student: Submission?, markID: UUID?) {
        guard let student, let ref = feedSpec?.questionRef else { return }
        feedJump = FeedJump(
            ref: ref,
            studentID: student.id,
            markID: markID,
            token: (feedJump?.token ?? 0) + 1
        )
    }


    /// Re-anchors this student's stored results against the OCR ground truth
    /// — repairs marks the AI dropped on the wrong page or in empty space —
    /// then sharpens them with the vision pass's answer boxes.
    private func reanchorCurrent() {
        guard reanchoredSubmissions.insert(current.id).inserted else { return }
        let submission = current
        let refs = sortedSpecs.map(\.questionRef)
        Task {
            await AnchorPlacementService.repairAnchors(for: submission, offMain: true)
            await refineAnchorsWithRegions(for: submission, refs: refs)
        }
    }

    /// Asks the region store for this paper's boxes (cached or fresh) and
    /// moves any mark that the model's answer box says is in the wrong place.
    private func refineAnchorsWithRegions(for submission: Submission, refs: [String]) async {
        guard !refs.isEmpty, !submission.results.isEmpty else { return }
        // Ask each page only about the questions the rubric prints on it.
        // Handing the whole paper's refs to every page is how the model came
        // back with a plausible box for a question from another page, and how
        // that box then pulled a mark into it.
        let pageIndexByRef = Dictionary(
            sortedSpecs.map { ($0.questionRef, $0.blankPageIndex) },
            uniquingKeysWith: { first, _ in first }
        )
        var byPage: [Int: [String: QuestionRegion]] = [:]
        for page in submission.pages {
            let pageRefs = PageRegionScope.refs(
                refs,
                on: page.pageIndex,
                pageIndexByRef: pageIndexByRef
            )
            guard !pageRefs.isEmpty else { continue }
            if let regions = await PageRegionStore.shared.regions(
                pageID: page.id,
                pageIndex: page.pageIndex,
                imageRelativePath: page.imageRelativePath,
                refs: pageRefs
            ) {
                byPage[page.pageIndex] = regions
            }
        }
        guard !byPage.isEmpty else { return }
        if QuestionRegionAnchoring.apply(byPage, to: submission) {
            refreshSubmissionStatus(for: submission)
        }
    }


    /// Fresh ink only: the strokes are already in the model by the time this
    /// fires, so all that is left is getting them to disk and re-exporting the
    /// flattened paper. Both are slow on purpose — a teacher writes for
    /// minutes, and saving or re-rendering a PDF between ticks is what made
    /// the pen feel heavy.
    private func commitInk(_ submission: Submission) {
        inkSaveWorkItem?.cancel()
        let context = modelContext
        let save = DispatchWorkItem { try? context.save() }
        inkSaveWorkItem = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: save)
        MarkedPDFSyncService.shared.schedule(for: submission, assignment: assignment, debounce: 8)
    }

    private func saveScoreBoxLayouts(_ layouts: [Int: ScoreBoxCustomization]) throws {
        let previousData = assignment.scoreBoxLayoutData
        let previous = assignment.scoreBoxLayouts
        let changed = Set(previous.keys).union(layouts.keys).filter { previous[$0] != layouts[$0] }
        var updated = layouts
        for page in changed {
            var layout = updated[page] ?? .init()
            layout.hasLayoutEdits = true
            updated[page] = layout
        }
        assignment.scoreBoxLayouts = updated
        do {
            try modelContext.save()
        } catch {
            assignment.scoreBoxLayoutData = previousData
            throw error
        }
        MarkedPDFSyncService.shared.refreshLayout(for: assignment, pageIndexes: changed)
    }

    /// When every question in the rubric is decided, the submission is
    /// reviewed and its total updates immediately (plan §5.3). Any decision or
    /// fresh ink also queues a debounced re-upload of the flattened paper to
    /// Drive.
    /// Marks written in a burst are flushed together. A reconcile, a model
    /// save and a Drive schedule per box, each inside the stroke that wrote it,
    /// is what made moving between score boxes feel heavy.
    private func refreshSubmissionStatus(for submission: Submission) {
        pendingRefreshes[submission.id] = submission
        refreshFlush?.cancel()
        let work = DispatchWorkItem { flushPendingRefreshes() }
        refreshFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func flushPendingRefreshes() {
        refreshFlush?.cancel()
        refreshFlush = nil
        let pending = Array(pendingRefreshes.values)
        pendingRefreshes.removeAll()
        guard !pending.isEmpty else { return }
        for submission in pending {
            SubmissionProgress.reconcile(submission)
        }
        // Mark decisions must not ride on autosave — a teardown right after
        // settling a paper would otherwise lose them.
        try? modelContext.save()
        for submission in pending {
            MarkedPDFSyncService.shared.schedule(for: submission, assignment: assignment)
        }
    }

}

/// Live viewport of the paper scroller — updated from the scroll view's
/// delegate at gesture rate. Kept out of the workspace's `@State` so a zoom
/// tick or a page change invalidates only `WorkspaceRail`, never the
/// workspace body (whose re-evaluation would recompute the review pages and
/// rebuild the hosted page stack mid-pinch).
@Observable final class PageViewportState {
    var zoomPercent = 100
    var visiblePage = 0
}

/// The floating tool rail, split out of the workspace so it alone observes
/// `PageViewportState`. Reading the viewport here registers the dependency on
/// this view only: the pager and zoom chip still update live while pinching
/// or scrolling, and nothing above re-evaluates.
private struct WorkspaceRail: View {
    @ObservedObject var controller: CanvasToolController
    let viewport: PageViewportState
    let feedsQuestions: Bool
    let pageCount: Int
    /// The feed's section position and magnification stand in for the page
    /// pager while the question feed is on screen.
    let feedIndex: Int
    @Binding var feedZoom: CGFloat
    let showsComments: Bool
    let onToggleComments: () -> Void
    let showsAnswerAreas: Bool
    let onToggleAnswerAreas: () -> Void
    let availableWidth: CGFloat
    let onGotoPage: (Int) -> Void

    var body: some View {
        MarkingToolBar(
            controller: controller,
            pageCount: pageCount,
            visiblePage: feedsQuestions ? feedIndex : viewport.visiblePage,
            onGotoPage: onGotoPage,
            // Highlights work in both modes now: in the feed, a highlight is
            // drawn on the student's page under the crop it was drawn in.
            bookmarksEnabled: true,
            showsComments: showsComments,
            onToggleComments: onToggleComments,
            showsAnswerAreas: showsAnswerAreas,
            onToggleAnswerAreas: onToggleAnswerAreas,
            showsNavigation: true,
            // The rail may only use the width the drawer leaves it.
            availableWidth: availableWidth
        )
        .frame(maxWidth: availableWidth)
    }
}

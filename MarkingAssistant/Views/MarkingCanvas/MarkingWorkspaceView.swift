import PDFKit
import PencilKit
import SwiftData
import SwiftUI

/// The marking workspace: student switcher on top, continuous vertical pages,
/// floating tool strip (ink + bookmark tool), AI suggestion ink with
/// accept/decline, and the reference drawer. Students swap in place — no
/// navigation stack growth.
struct MarkingWorkspaceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var shell: LibraryShellModel

    let assignment: Assignment
    let startSubmission: Submission
    /// Optional page to scroll to on open (bookmark jump from the assignment screen).
    var focusPage: Int?

    // StateObject (not State) — the workspace must observe the controller's
    // published changes so the zoom scroller's pan recognizer flips between
    // scroll and ink modes when the tool changes.
    @StateObject private var controller = CanvasToolController()
    @State private var drawerPresented = false
    /// Width of the right-hand reference sidebar; the drag handle changes it
    /// and the paper takes whatever is left.
    @State private var drawerWidth: CGFloat = 380
    @State private var drawerDragBase: CGFloat?
    @State private var studentIndex = 0
    @State private var switchDirection: Edge = .trailing
    @State private var visiblePage = 0
    @State private var zoomPercent = 100
    /// The workspace collapses the sidebar for full paper width (Goodnotes
    /// behaviour) and restores it on the way back.
    @State private var sidebarWasVisible = false
    /// Bumped whenever bookmarks change — relationship-array mutations don't
    /// reliably invalidate Observation, so the re-host is driven explicitly.
    @State private var bookmarkEpoch = 0
    /// The bookmark whose note composer is open — set the moment a highlight
    /// is drawn (leave a note right away) and from the overlay's note chip.
    @State private var noteBookmark: BookmarkRect?
    /// Submissions already re-anchored this session — the repair is
    /// idempotent, but skipping the OCR reload keeps re-appears free.
    @State private var reanchoredSubmissions: Set<UUID> = []

    private var students: [Submission] {
        assignment.submissions.sorted {
            $0.studentName.compare($1.studentName, options: .caseInsensitive, locale: nil) == .orderedAscending
        }
    }

    private var current: Submission {
        students.indices.contains(studentIndex) ? students[studentIndex] : startSubmission
    }

    private var pages: [SubmissionPage] {
        current.pages.sorted { $0.pageIndex < $1.pageIndex }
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
        current.results.filter { $0.state == .suggested }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            content
                .safeAreaInset(edge: .bottom) {
                    toolStrip
                }

            if drawerPresented {
                resizeHandle
                ReferenceSidebar(
                    results: sortedResults,
                    specs: sortedSpecs,
                    schemeURL: schemeURL,
                    onJump: { page in
                        controller.pageCommands?.scrollToPage(page)
                    },
                    onClose: { drawerPresented = false }
                )
                .frame(width: drawerWidth)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .trailing).combined(with: .opacity)
                )
            }
        }
        .background(MAColor.surfaceLow)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                studentSwitcher
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    scorePill
                    if suggestedCount > 0 {
                        confirmAllMenu
                    }
                    referenceButton
                }
            }
        }
        .animation(MASpring.resolved(.default, reduceMotion: reduceMotion), value: drawerPresented)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: current.id)
        .sheet(
            item: $noteBookmark,
            onDismiss: {
                // Re-host so overlays pick up the (possibly new) note badge.
                bookmarkEpoch += 1
                // The note binds live — persist whatever was typed and let
                // the detail screen's bookmark rows see it.
                try? modelContext.save()
                NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
            }
        ) { bookmark in
            BookmarkNoteSheet(bookmark: bookmark)
        }
        .onChange(of: current.id) { _, _ in
            // A fresh student opens a fresh scroller.
            visiblePage = 0
            zoomPercent = 100
            reanchorCurrent()
        }
        .onAppear {
            studentIndex = students.firstIndex { $0.id == startSubmission.id } ?? 0
            reanchorCurrent()
            if shell.sidebarVisible {
                withAnimation(MASpring.resolved(.default, reduceMotion: reduceMotion)) {
                    shell.sidebarVisible = false
                }
                sidebarWasVisible = true
            }
            if let focusPage {
                // Land on the bookmarked page once the scroller has laid out.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    controller.pageCommands?.scrollToPage(focusPage)
                }
            }
        }
        .onDisappear {
            if sidebarWasVisible {
                shell.sidebarVisible = true
                sidebarWasVisible = false
            }
        }
    }

    // MARK: Top bar pieces

    private var studentSwitcher: some View {
        HStack(spacing: 4) {
            Button {
                moveStudent(-1)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                    Text("Previous Student")
                        .font(.maLabelSM)
                        .lineLimit(1)
                }
                .foregroundStyle(studentIndex == 0 ? MAColor.outline : MAColor.onSurface)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
                .fixedSize()
            }
            .disabled(studentIndex == 0)
            .accessibilityLabel("Previous Student")
            .accessibilityIdentifier("studentPrev")

            VStack(spacing: 1) {
                Text(current.studentName)
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Text("\(studentIndex + 1) of \(students.count)")
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            .frame(minWidth: 110, maxWidth: 160)

            Button {
                moveStudent(1)
            } label: {
                HStack(spacing: 4) {
                    Text("Next Student")
                        .font(.maLabelSM)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(studentIndex == students.count - 1 ? MAColor.outline : MAColor.onSurface)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
                .fixedSize()
            }
            .disabled(studentIndex == students.count - 1)
            .accessibilityLabel("Next Student")
            .accessibilityIdentifier("studentNext")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.hairline, lineWidth: 0.5)
        }
        .shadow(color: MAShadow.tint.opacity(0.1), radius: 8, x: 0, y: 3)
    }

    private var scorePill: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(confirmedTotal > 0 ? MAInk.pen : MAColor.outline)
            Text(Format.score(confirmedTotal, max: assignment.maxTotal))
                .font(.maScore(15))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(MASpring.resolved(.snap, reduceMotion: false), value: confirmedTotal)
                .foregroundStyle(confirmedTotal > 0 ? MAColor.primary : MAColor.onSurfaceVariant)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .accessibilityIdentifier("scorePill")
    }

    private var confirmAllMenu: some View {
        Menu {
            Button {
                confirmAllHighConfidence()
            } label: {
                Label("Confirm All High-Confidence", systemImage: "checkmark.seal")
            }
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
        .accessibilityIdentifier("confirmAllMenu")
    }

    private var referenceButton: some View {
        Button {
            drawerPresented.toggle()
        } label: {
            Image(systemName: "sidebar.right")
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

    /// Drag handle between the paper and the sidebar. Dragging left widens
    /// the sidebar (and shrinks the paper), dragging right gives it back.
    private var resizeHandle: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(MAColor.outlineVariant.opacity(0.65))
                .frame(width: 4, height: 48)
        }
        .frame(width: 16)
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in
                    let base = drawerDragBase ?? drawerWidth
                    if drawerDragBase == nil { drawerDragBase = drawerWidth }
                    drawerWidth = min(max(base - value.translation.width, 280), 720)
                }
                .onEnded { _ in drawerDragBase = nil }
        )
        .accessibilityLabel("Resize reference sidebar")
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
                    allResults: current.results,
                    allBookmarks: sortedBookmarks,
                    bookmarkEpoch: bookmarkEpoch,
                    onStateChange: { refreshSubmissionStatus(for: current) },
                    // Bookmark model mutations live here — the hosted page
                    // stack can't reach the environment's model context.
                    onCreateBookmark: { pageIndex, normalizedRect in
                        let bookmark = BookmarkRect(
                            pageIndex: pageIndex,
                            originX: normalizedRect.origin.x,
                            originY: normalizedRect.origin.y,
                            width: normalizedRect.width,
                            height: normalizedRect.height
                        )
                        bookmark.submission = current
                        modelContext.insert(bookmark)
                        bookmarkEpoch += 1
                        // Autosave alone can lose this if the app is torn
                        // down before the runloop idles — persist now.
                        try? modelContext.save()
                        NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
                        MAHaptic.fire(.light)
                        // The highlight is down — ask for its note immediately.
                        noteBookmark = bookmark
                    },
                    onDeleteBookmark: { bookmark in
                        modelContext.delete(bookmark)
                        bookmarkEpoch += 1
                        try? modelContext.save()
                        NotificationCenter.default.post(name: .bookmarkStoreChanged, object: nil)
                    },
                    onEditNoteBookmark: { bookmark in
                        noteBookmark = bookmark
                    },
                    onVisiblePage: { visiblePage = $0 },
                    onZoomChange: { zoomPercent = $0 }
                )
                .ignoresSafeArea(edges: .bottom)
                .id(current.id)
                .transition(
                    reduceMotion ? .opacity :
                        .asymmetric(
                            insertion: .move(edge: switchDirection).combined(with: .opacity),
                            removal: .opacity
                        )
                )
            }
        }
    }

    private var toolStrip: some View {
        MarkingToolBar(
            controller: controller,
            pageCount: pages.count,
            visiblePage: visiblePage,
            zoomPercent: zoomPercent,
            onGotoPage: { controller.pageCommands?.scrollToPage($0) }
        )
        .padding(.bottom, 8)
    }

    private func moveStudent(_ direction: Int) {
        let next = studentIndex + direction
        guard students.indices.contains(next) else { return }
        switchDirection = direction < 0 ? .leading : .trailing
        MAHaptic.fire(.light)
        withAnimation(MASpring.resolved(.default, reduceMotion: reduceMotion)) {
            studentIndex = next
        }
    }

    /// Re-anchors this student's stored results against the OCR ground truth
    /// — repairs marks the AI dropped on the wrong page or in empty space.
    private func reanchorCurrent() {
        guard reanchoredSubmissions.insert(current.id).inserted else { return }
        let submission = current
        Task { AnchorPlacementService.repairAnchors(for: submission) }
    }

    /// One-tap accept for every high-confidence suggestion — still just
    /// accepting, nothing hand-edited.
    private func confirmAllHighConfidence() {
        let targets = current.results.filter { $0.state == .suggested && $0.confidence == .high }
        for (index, result) in targets.enumerated() {
            withAnimation(MASpring.resolved(.settle, reduceMotion: reduceMotion).delay(Double(index) * 0.04)) {
                result.finalMark = result.aiMark
                result.teacherFeedback = result.aiFeedback
                result.state = .confirmed
            }
        }
        if !targets.isEmpty { MAHaptic.fire(.success) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            refreshSubmissionStatus(for: current)
        }
    }

    /// When every question is decided, the submission is reviewed and its
    /// total updates immediately (plan §5.3).
    private func refreshSubmissionStatus(for submission: Submission) {
        let results = submission.results
        guard !results.isEmpty else { return }
        let undecided = results.filter {
            $0.state == .suggested || ($0.state == .rejected && !$0.markedByHand)
        }
        if undecided.isEmpty {
            submission.totalFinalMark = results.filter(\.hasDecidedMark).map(\.finalMark).reduce(0, +)
            if submission.status != .exported {
                submission.status = .reviewed
            }
        }
        // Mark decisions must not ride on autosave — a teardown right after
        // settling a paper would otherwise lose them.
        try? modelContext.save()
    }

}

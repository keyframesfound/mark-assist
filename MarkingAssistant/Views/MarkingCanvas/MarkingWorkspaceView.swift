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
    /// Position in reading order for question-by-question mode.
    @State private var questionIndex = 0
    /// Whose paper is on screen in question mode. Question mode keeps its own
    /// position so that walking a question never disturbs where the teacher
    /// was in whole-paper review.
    @State private var questionStudentID: UUID?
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
        if isQuestionMode {
            // Stay on the chosen student while their page is on screen; a new
            // question moves the choice out of scope and we open on its first.
            let pool = questionStudents
            if let questionStudentID,
               let match = pool.first(where: { $0.id == questionStudentID }) {
                return match
            }
            return pool.first ?? startSubmission
        }
        return students.indices.contains(studentIndex) ? students[studentIndex] : startSubmission
    }

    /// The students a question can actually be marked on, in name order. A
    /// paper with no page for the question is skipped — paging through blanks
    /// only slows the pass down; the assignment screen is where missing work
    /// is chased.
    private var questionStudents: [Submission] {
        guard let spec = currentSpec else { return students }
        return students.filter { questionPageIndex(for: $0, spec: spec) != nil }
    }

    /// Which page of `student`'s paper holds `spec` — the AI's page when it
    /// marked the question, otherwise the blank paper's page for it.
    private func questionPageIndex(for student: Submission, spec: QuestionSpec) -> Int? {
        let result = student.results.first { $0.questionRef == spec.questionRef }
        let pageIndex = result?.pageIndex ?? spec.blankPageIndex
        return student.pages.contains { $0.pageIndex == pageIndex } ? pageIndex : nil
    }

    /// 1-based position and total for the student counter.
    private var studentPosition: Int {
        if isQuestionMode {
            return (questionStudents.firstIndex { $0.id == current.id } ?? 0) + 1
        }
        return studentIndex + 1
    }

    private var studentCount: Int {
        isQuestionMode ? questionStudents.count : students.count
    }

    private var pages: [SubmissionPage] {
        current.pages.sorted { $0.pageIndex < $1.pageIndex }
    }

    /// Whole-paper review (the default) or one question across the class.
    private var isQuestionMode: Bool { assignment.markingMode == .perQuestion }

    private var currentSpec: QuestionSpec? {
        sortedSpecs.indices.contains(questionIndex) ? sortedSpecs[questionIndex] : nil
    }

    /// What the canvas shows. Question mode shows one student's page for the
    /// current question — full paper width, one student at a time.
    private var reviewPages: [ReviewPage] {
        if isQuestionMode { return questionPage.map { [$0] } ?? [] }
        return pages.map { page in
            ReviewPage(
                page: page,
                results: current.results.filter { $0.pageIndex == page.pageIndex },
                bookmarks: current.bookmarks.filter { $0.pageIndex == page.pageIndex }
            )
        }
    }

    /// The page on screen in question mode: *this* student's page holding the
    /// current question.
    ///
    /// The class is walked twice over — first every student's 1(b), then every
    /// student's 2 — so each screen is one question from one paper, and the
    /// teacher never has half a dozen pages competing for attention. Only the
    /// current question's mark is drawn: the rest of the paper belongs to the
    /// other questions.
    private var questionPage: ReviewPage? {
        guard let spec = currentSpec,
              let pageIndex = questionPageIndex(for: current, spec: spec),
              let page = current.pages.first(where: { $0.pageIndex == pageIndex })
        else { return nil }
        return ReviewPage(
            page: page,
            results: current.results.filter {
                $0.pageIndex == pageIndex && $0.questionRef == spec.questionRef
            },
            bookmarks: current.bookmarks.filter { $0.pageIndex == pageIndex },
            studentLabel: current.studentName
        )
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
        if isQuestionMode {
            guard let ref = currentSpec?.questionRef else { return 0 }
            return students.reduce(0) { total, student in
                total + student.results.filter { $0.questionRef == ref && $0.state == .suggested }.count
            }
        }
        return current.results.filter { $0.state == .suggested }.count
    }

    var body: some View {
        GeometryReader { geo in
            // The canvas is sized explicitly and the drawer is pinned to the
            // trailing edge over it. Both are anchored, so neither can be
            // pushed past the screen edge by the other: widening the drawer
            // used to shove its own ✕ off the right of the display.
            let sidebarSpace = drawerPresented ? drawerWidth + Self.resizeHandleWidth : 0
            ZStack(alignment: .topLeading) {
                content
                    .frame(
                        width: max(geo.size.width - sidebarSpace, 320),
                        alignment: .leading
                    )
                    .safeAreaInset(edge: .bottom) {
                        toolStrip
                    }
                    // Hold the canvas on the leading edge: a ZStack aligned
                    // trailing would slide the paper under the drawer.
                    .frame(width: geo.size.width, alignment: .leading)

                if drawerPresented {
                    HStack(spacing: 0) {
                        resizeHandle(maxWidth: geo.size.width)
                        ReferenceSidebar(
                            results: sortedResults,
                            specs: sortedSpecs,
                            bookmarks: sortedBookmarks,
                            schemeURL: schemeURL,
                            onJump: { result in
                                if isQuestionMode {
                                    if let index = sortedSpecs.firstIndex(where: { $0.questionRef == result.questionRef }) {
                                        questionIndex = index
                                        // Question mode also lands on the
                                        // student who owns the mark.
                                        if let owner = result.submission,
                                           let ownerIndex = students.firstIndex(where: { $0.id == owner.id }) {
                                            studentIndex = ownerIndex
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                            controller.pageCommands?.scrollToPage(0)
                                        }
                                    }
                                } else {
                                    controller.pageCommands?.scrollToQuestion(
                                        pageIndex: result.pageIndex,
                                        anchorY: result.anchorY
                                    )
                                }
                            },
                            onJumpToBookmark: { bookmark in
                                controller.pageCommands?.scrollToBookmark(bookmark)
                            },
                            onClose: { drawerPresented = false }
                        )
                        .frame(width: drawerWidth)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .trailing).combined(with: .opacity)
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(MAColor.surfaceLow)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if isQuestionMode {
                    questionModeSwitcher
                } else {
                    studentSwitcher
                }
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
            questionStudentID = startSubmission.id
            reanchorCurrent()
            if shell.sidebarVisible {
                // Collapse instantly — the paper must lay out once, at its
                // final width, instead of rescaling halfway through the push.
                shell.sidebarVisible = false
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
            MarkedPDFSyncService.shared.flush(for: current, assignment: assignment)
            if sidebarWasVisible {
                shell.sidebarVisible = true
                sidebarWasVisible = false
            }
        }
    }

    // MARK: Top bar pieces

    /// One stepper: ‹ label / title · position ›.
    ///
    /// `compact` drops the wordy label and keeps just the chevron — question
    /// mode shows two steppers side by side, so both have to stay narrow.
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

    /// Question-by-question mode walks two levels: the class down one
    /// question, then the next question from the top of the class. Both
    /// steppers sit in the bar, students first in visual weight because a
    /// teacher moves through them far more often.
    private var questionModeSwitcher: some View {
        HStack(spacing: 8) {
            stepperCapsule(
                previousLabel: "Previous Question",
                nextLabel: "Next Question",
                previousID: "questionPrev",
                nextID: "questionNext",
                previousEnabled: questionIndex > 0,
                nextEnabled: questionIndex < sortedSpecs.count - 1,
                compact: true,
                onPrevious: { moveQuestion(-1) },
                onNext: { moveQuestion(1) }
            ) {
                VStack(spacing: 1) {
                    Text(currentSpec?.questionRef ?? "—")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                        .lineLimit(1)
                    Text("Q \(questionIndex + 1) of \(max(sortedSpecs.count, 1))")
                        .font(.maCaption.monospacedDigit())
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }
            }

            stepperCapsule(
                previousLabel: "Previous Student",
                nextLabel: "Next Student",
                previousID: "studentPrev",
                nextID: "studentNext",
                previousEnabled: studentPosition > 1,
                nextEnabled: studentPosition < studentCount,
                compact: true,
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
    }

    private var scorePill: some View {
        HStack(spacing: 5) {
            Image(systemName: isQuestionMode ? "list.number" : "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(confirmedTotal > 0 ? MAInk.pen : MAColor.outline)
            if isQuestionMode, let spec = currentSpec {
                Text("\(spec.questionRef) · \(Format.mark(spec.maxMark)) marks")
                    .font(.maLabelMD)
                    .monospacedDigit()
                    .foregroundStyle(MAColor.onSurfaceVariant)
            } else {
                Text(Format.score(confirmedTotal, max: assignment.maxTotal))
                    .font(.maScore(15))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(MASpring.resolved(.snap, reduceMotion: false), value: confirmedTotal)
                    .foregroundStyle(confirmedTotal > 0 ? MAColor.primary : MAColor.onSurfaceVariant)
            }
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
    ///
    /// The drag itself is a UIKit pan (`ResizeHandleSurface`): a SwiftUI
    /// drag restarted its translation whenever the width change re-rendered
    /// the handle, so the divider moved at about half the finger's distance.
    /// The paper debounces its own reflow, so the drag never re-renders a
    /// page mid-gesture.
    /// Width of the grab strip between paper and drawer.
    private static let resizeHandleWidth: CGFloat = 22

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
                    drawerWidth = min(max(base - translationX, 280), ceiling)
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
            if reviewPages.isEmpty {
                EmptyStateView(
                    symbol: "photo.on.rectangle.angled",
                    title: isQuestionMode ? "No Page for This Question" : "No Pages Rendered",
                    message: isQuestionMode
                        ? "This student's paper has no page holding \(currentSpec?.questionRef ?? "the question")."
                        : "This student's PDF has not been rasterised yet."
                )
            } else {
                PageZoomScroller(
                    pages: reviewPages,
                    controller: controller,
                    bookmarkEpoch: bookmarkEpoch,
                    onStateChange: { submission in
                        refreshSubmissionStatus(for: submission)
                    },
                    // Bookmark model mutations live here — the hosted page
                    // stack can't reach the environment's model context.
                    onCreateBookmark: { submission, pageIndex, normalizedRect in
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
                    // Moving a highlight binds straight into the model while
                    // the finger is down; this fires once on release so the
                    // new position reaches disk (and the detail screen's
                    // bookmark rows) without a save on every frame.
                    onMoveBookmark: { _ in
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
                .id("\(current.id.uuidString)-\(isQuestionMode ? questionIndex : -1)")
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
            pageCount: max(reviewPages.count, 1),
            visiblePage: visiblePage,
            zoomPercent: zoomPercent,
            onGotoPage: { controller.pageCommands?.scrollToPage($0) },
            // Question mode shows one student's page, so highlights belong to
            // that paper exactly as they do in whole-paper review.
            bookmarksEnabled: true
        )
        .padding(.bottom, 8)
    }

    private func moveStudent(_ direction: Int) {
        if isQuestionMode {
            // Walk the papers that have this question, not the whole roster.
            let pool = questionStudents
            guard let index = pool.firstIndex(where: { $0.id == current.id }) else { return }
            let next = index + direction
            guard pool.indices.contains(next) else { return }
            MarkedPDFSyncService.shared.flush(for: current, assignment: assignment)
            switchDirection = direction < 0 ? .leading : .trailing
            MAHaptic.fire(.light)
            withAnimation(MASpring.resolved(.default, reduceMotion: reduceMotion)) {
                questionStudentID = pool[next].id
            }
            return
        }
        let next = studentIndex + direction
        guard students.indices.contains(next) else { return }
        // Leaving this paper — push any debounced Drive upload now.
        MarkedPDFSyncService.shared.flush(for: current, assignment: assignment)
        switchDirection = direction < 0 ? .leading : .trailing
        MAHaptic.fire(.light)
        withAnimation(MASpring.resolved(.default, reduceMotion: reduceMotion)) {
            studentIndex = next
        }
    }

    /// One question at a time across the class. Forward through the paper
    /// restarts at the first student — every 1(b) is finished before 2 begins
    /// — while stepping back keeps the teacher on the student they were
    /// looking at, so a correction doesn't mean finding them again.
    private func moveQuestion(_ direction: Int) {
        let next = questionIndex + direction
        guard sortedSpecs.indices.contains(next) else { return }
        if direction > 0 {
            // Next question starts from the top of the class again.
            studentIndex = 0
            questionStudentID = nil
        }
        MAHaptic.fire(.light)
        switchDirection = direction < 0 ? .leading : .trailing
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            questionIndex = next
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            controller.pageCommands?.scrollToPage(0)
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
    /// accepting, nothing hand-edited. In question mode it applies to the
    /// current question across the whole class.
    private func confirmAllHighConfidence() {
        let targets: [QuestionResult]
        if isQuestionMode {
            guard let ref = currentSpec?.questionRef else { return }
            targets = students
                .flatMap(\.results)
                .filter { $0.questionRef == ref && $0.state == .suggested && $0.confidence == .high }
        } else {
            targets = current.results.filter { $0.state == .suggested && $0.confidence == .high }
        }
        for (index, result) in targets.enumerated() {
            withAnimation(MASpring.resolved(.settle, reduceMotion: reduceMotion).delay(Double(index) * 0.04)) {
                result.finalMark = result.aiMark
                result.teacherFeedback = result.aiFeedback
                result.state = .confirmed
            }
        }
        if !targets.isEmpty { MAHaptic.fire(.success) }
        let touched = Set(targets.compactMap(\.submission))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for submission in touched.isEmpty ? [current] : Array(touched) {
                refreshSubmissionStatus(for: submission)
            }
        }
    }

    /// When every question is decided, the submission is reviewed and its
    /// total updates immediately (plan §5.3). Any decision or fresh ink also
    /// queues a debounced re-upload of the flattened paper to Drive.
    private func refreshSubmissionStatus(for submission: Submission) {
        let results = submission.results
        if !results.isEmpty {
            let undecided = results.filter {
                $0.state == .suggested || ($0.state == .rejected && !$0.markedByHand)
            }
            if undecided.isEmpty {
                submission.totalFinalMark = results.filter(\.hasDecidedMark).map(\.finalMark).reduce(0, +)
                if submission.status != .exported {
                    submission.status = .reviewed
                }
            }
        }
        // Mark decisions must not ride on autosave — a teardown right after
        // settling a paper would otherwise lose them.
        try? modelContext.save()
        MarkedPDFSyncService.shared.schedule(for: submission, assignment: assignment)
    }

}

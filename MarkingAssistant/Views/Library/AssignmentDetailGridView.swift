import SwiftData
import SwiftUI

extension Notification.Name {
    /// Posted just before an assignment is deleted, with the assignment's id.
    /// Screens showing that assignment leave first: reading a deleted
    /// SwiftData model traps.
    static let assignmentWillBeDeleted = Notification.Name("AssignmentWillBeDeleted")
}

/// A full-screen marking canvas waiting to be presented.
///
/// The workspace is a cover, not a navigation push. Pushing it inside the
/// library split view removed the sidebar from the HStack mid-transition, so
/// the paper laid out once at the narrow width and rescaled when the column
/// widened (the blank canvas that "moved itself" on open), and the sidebar
/// only came back after the pop animation had already finished (the panel
/// appearing suddenly on exit). A cover leaves the library — sidebar and all —
/// exactly as it was underneath.
struct WorkspaceLaunch: Identifiable {
    let id = UUID()
    let submission: Submission
    var focusPage: Int?
    var entry: WorkspaceEntry
}

/// Assignment detail: marking control + Drive refresh, master documents,
/// review bookmarks, and the student submission grid. The paper-pipeline
/// stages (import → rubric → marking) surface through the queue monitor.
struct AssignmentDetailGridView: View {
    @EnvironmentObject private var shell: LibraryShellModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    private let queueMonitor = MarkingQueueMonitor.shared
    /// What the import pipeline is doing for this assignment right now.
    @ObservedObject private var pipelineMonitor = AssignmentPipelineMonitor.shared

    let assignment: Assignment

    @State private var editingDetails = false
    @State private var pickingBlankPaper = false
    @State private var pickingScheme = false
    @State private var importingDoc: AssignmentDocumentLoader.DocKind?
    @State private var importError: String?
    /// The full-screen rubric + score-box setup. One screen for both, opened
    /// on the pane the teacher tapped.
    ///
    /// Held as one item rather than a Bool beside a pane: two states set in a
    /// single tap would present with the pane from the previous body pass. The
    /// request carries its own identity too, so reopening the screen after a
    /// Cancel starts from the saved layout rather than the discarded draft.
    @State private var markingSetupRequest: MarkingSetupRequest?
    @State private var showingDrivePicker = false
    @State private var showingCropSetup = false
    @State private var showingSchemeQuestions = false
    /// The auto-open is once per visit, not on every re-render.
    @State private var offeredCropSetup = false
    @State private var isSyncing = false
    @State private var syncProgress: (done: Int, total: Int)?
    @State private var syncError: String?
    @State private var syncSummary: String?
    /// True while the assignment is being deleted. The body must stop touching
    /// the SwiftData model before it goes: reading a deleted object traps.
    @State private var leaving = false
    /// The one automatic attempt per visit to move a half-built assignment on.
    @State private var autoAdvanceStarted = false
    @State private var shareItems: [Any]?
    @State private var isExporting = false
    /// Papers written so far in a ZIP export. A class takes long enough that a
    /// silent button looks broken, and the old export showed nothing at all.
    @State private var exportProgress: (done: Int, total: Int)?
    /// The paper the teacher tapped. Set → the marking canvas covers the window.
    @State private var workspaceLaunch: WorkspaceLaunch?
    /// Bumped on bookmark store changes — relationship-array mutations from
    /// the workspace don't invalidate this view's Observation, so the Review
    /// Bookmarks list (and card count capsules) would otherwise go stale.
    @State private var bookmarkRevision = 0
    /// Every bookmark as a crop of its page, presented over the class page.
    @State private var showingBookmarkCrops = false
    /// A crop tapped on that screen. The workspace is opened from the cover's
    /// onDismiss, not while the cover is still going away: presenting a second
    /// full-screen cover in the same transition is silently swallowed.
    @State private var pendingBookmarkOpen: (submission: Submission, pageIndex: Int)?

    private var submissions: [Submission] {
        assignment.submissions.sorted { $0.studentName.compare($1.studentName, options: .caseInsensitive, locale: nil) == .orderedAscending }
    }

    private var reviewedCount: Int {
        assignment.submissions.filter { $0.status == .reviewed || $0.status == .exported }.count
    }

    private var queuedCount: Int {
        assignment.submissions.filter { $0.status == .queued }.count
    }

    private var queuePhase: MarkingQueueMonitor.Phase {
        queueMonitor.phase(for: assignment.id)
    }

    /// Every review bookmark across the class, in reading order. Built once per
    /// pass from the already-sorted submissions and threaded into the section.
    private func bookmarkRows(
        for submissions: [Submission]
    ) -> [(submission: Submission, bookmark: BookmarkRect)] {
        var rows: [(Submission, BookmarkRect)] = []
        for submission in submissions {
            for bookmark in submission.bookmarks.sorted(by: {
                $0.pageIndex == $1.pageIndex ? $0.createdAt < $1.createdAt : $0.pageIndex < $1.pageIndex
            }) {
                rows.append((submission, bookmark))
            }
        }
        return rows
    }

    var body: some View {
        Group {
            if leaving {
                // The assignment was deleted. Leave first; the rest of this
                // view reads the model and must not run again.
                Color.clear
                    .onAppear { dismiss() }
            } else {
                content
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .assignmentWillBeDeleted)) { note in
            if (note.object as? UUID) == assignment.id {
                leaving = true
            }
        }
        .fullScreenCover(item: $workspaceLaunch) { launch in
            WorkspaceCover(assignment: assignment, launch: launch)
        }
    }

    /// One way into the canvas: the cover does the presenting, so every entry
    /// point behaves the same and the library never reflows.
    private func openWorkspace(
        _ submission: Submission,
        entry: WorkspaceEntry,
        focusPage: Int? = nil
    ) {
        MAHaptic.fire(.light)
        workspaceLaunch = WorkspaceLaunch(
            submission: submission,
            focusPage: focusPage,
            entry: entry
        )
    }

    private var content: some View {
        // One sort and one bookmark build per pass, threaded into the sections
        // below instead of being recomputed by each of them.
        let submissions = self.submissions
        let bookmarkRows = self.bookmarkRows(for: submissions)
        return Group {
            if assignment.submissions.isEmpty {
                // A fresh assignment has no papers yet — but the pipeline may
                // be downloading them. Keep the engine strip on screen so the
                // teacher sees the bar instead of an empty shelf.
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if isPreparing {
                            controlStrip
                        }
                        emptyState
                    }
                    .padding(20)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        controlStrip
                        masterDocsRow
                        rubricStrip
                        markingEntrySection(submissions)
                        if !bookmarkRows.isEmpty {
                            bookmarkSection(bookmarkRows)
                        }
                        submissionGrid(submissions)
                    }
                    .padding(20)
                }
            }
        }
        .background(MAColor.surface)
        .overlay(alignment: .bottom) {
            if let exportProgress {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MAColor.primary)
                    Text(exportProgress.total > 0
                        ? "Building PDFs \(exportProgress.done) of \(exportProgress.total)"
                        : "Building PDFs…")
                        .font(.maLabelMD)
                        .monospacedDigit()
                        .foregroundStyle(MAColor.onSurface)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(MAColor.surfaceLowest, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(MAColor.paperEdge, lineWidth: 1)
                }
                .maElevation(.floating)
                .padding(.bottom, 24)
                .accessibilityIdentifier("exportProgress")
                .accessibilityLabel("Building PDFs")
                .accessibilityValue("\(exportProgress.done) of \(exportProgress.total)")
            }
        }
        .task {
            // A rubric extracted (or edited) before refs were canonical can
            // carry "©" where its paper prints "(C)". Heal it before anything
            // is looked up by ref.
            let repaired = QuestionRefRepair.canonicalise(assignment)
            // Papers marked before completion was checked against the rubric
            // can carry the wrong status. Re-derive them whenever the class
            // page opens so the banner and filters tell the truth.
            let changed = SubmissionProgress.prepareForReview(assignment)
            if repaired || changed {
                try? modelContext.save()
            }
            await autoAdvanceIfNeeded()
            offerCropSetupIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkStoreChanged)) { _ in
            bookmarkRevision += 1
        }
        .navigationTitle(assignment.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                SidebarRevealButton()
            }
            ToolbarItem(placement: .topBarTrailing) {
                actionCluster
            }
        }
        .fullScreenCover(isPresented: $showingCropSetup) {
            CropSetupView(assignment: assignment)
        }
        .fullScreenCover(
            isPresented: $showingBookmarkCrops,
            onDismiss: {
                guard let pending = pendingBookmarkOpen else { return }
                pendingBookmarkOpen = nil
                openWorkspace(
                    pending.submission,
                    entry: .wholePaper,
                    focusPage: pending.pageIndex
                )
            }
        ) {
            BookmarkCropsView(assignment: assignment) { submission, bookmark in
                // The cover must finish dismissing before another cover can
                // rise; hand the target to onDismiss.
                pendingBookmarkOpen = (submission, bookmark.pageIndex)
                showingBookmarkCrops = false
            }
        }
        .sheet(isPresented: $showingDrivePicker) {
            DriveFolderPickerSheet { folderID, folderName in
                assignment.driveSubmissionsFolderId = folderID
                assignment.driveSubmissionsFolderName = folderName
                Task {
                    await runRefresh()
                }
            }
        }
        .alert("Sync Failed", isPresented: Binding(
            get: { syncError != nil },
            set: { if !$0 { syncError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(syncError ?? "")
        }
        .sheet(isPresented: Binding(
            get: { shareItems != nil },
            set: { if !$0 { shareItems = nil } }
        )) {
            if let shareItems {
                ActivityView(items: shareItems)
            }
        }
        .sheet(isPresented: $editingDetails) {
            AssignmentEditorSheet(mode: .edit(assignment))
        }
        .sheet(isPresented: $showingSchemeQuestions) {
            SchemeClarificationSheet(assignment: assignment) {
                Task {
                    await AssignmentImportPipeline.startMarkingWhenReady(
                        assignment: assignment,
                        in: modelContext
                    )
                }
            }
        }
        // The same editor the marking canvas offers, reachable from the
        // assignment screen: the margin boxes are a property of the paper, so
        // arranging them belongs beside the rubric, not only inside a paper.
        // Both used to be popups on separate screens; they are one full-screen
        // page now, opened on whichever half was tapped.
        .fullScreenCover(item: $markingSetupRequest) { request in
            MarkingSetupView(
                assignment: assignment,
                pages: scoreBoxEditorPages,
                initialPane: request.pane,
                onSaveLayouts: saveScoreBoxLayouts,
                onClose: { markingSetupRequest = nil }
            )
            // A fresh screen per request: no draft survives a Cancel.
            .id(request.id)
        }
        .fileImporter(isPresented: $pickingBlankPaper, allowedContentTypes: [.pdf]) {
            handleDocPick($0, kind: .blankPaper)
        }
        .fileImporter(isPresented: $pickingScheme, allowedContentTypes: [.pdf]) {
            handleDocPick($0, kind: .scheme)
        }
        .alert("Couldn't Import PDF", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private var emptyState: some View {
        Group {
            if assignment.driveSubmissionsFolderId == nil && assignment.blankPaperRelativePath == nil {
                EmptyStateView(
                    symbol: "icloud.and.arrow.down",
                    title: "No Student Papers Yet",
                    message: "Upload student PDFs, the blank version, and the marking scheme to a Drive folder, then add work from it. Everything imports and marking starts on its own."
                )
            } else {
                EmptyStateView(
                    symbol: "person.2",
                    title: "Waiting for Student Work",
                    message: "This folder has no student PDFs yet. Tap Refresh once the papers are uploaded."
                )
            }
        }
    }

    // MARK: Marking control + refresh

    /// The guidelines' marking-engine banner: a deep navy container carrying
    /// progress, phase, and the primary control for the pipeline.
    private var controlStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MAColor.onPrimary)
                    .frame(width: 28, height: 28)
                    .background(
                        MAColor.onPrimaryContainer.opacity(0.2),
                        in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                    )
                Text("Marking Engine")
                    .font(.maLabelSM)
                    .tracking(0.8)
                    .foregroundStyle(MAColor.onPrimaryContainer)
                Spacer()
                phaseChip
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(bannerTitle)
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onPrimary)
                Text(bannerSubtitle)
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onPrimaryContainer)
            }

            if let (done, total) = progressValue, total > 0 {
                progressBar(done: done, total: total)
            } else if isPreparing {
                // Unmeasurable work: a rule with a segment travelling along it,
                // never a bar that pretends to know how far along it is.
                Group {
                    RuleSweep(
                        color: MAColor.onPrimary.opacity(0.9),
                        trackColor: MAColor.onPrimary.opacity(0.18),
                        thickness: 2
                    )
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Preparing the assignment")
            } else if let syncSummary {
                Text(syncSummary)
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onPrimaryContainer)
            }

            markingControl
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MAColor.primaryContainer,
            in: RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
        )
        .shadow(color: MAShadow.tint.opacity(0.18), radius: 10, x: 0, y: 4)
    }

    private var pipelineStatus: AssignmentPipelineMonitor.Status? {
        pipelineMonitor.status(for: assignment.id)
    }

    /// Downloading or reading the rubric: the engine is busy but nothing is
    /// waiting on the teacher.
    private var isPreparing: Bool {
        pipelineStatus != nil || isSyncing
    }

    private var preparingLabel: String {
        pipelineStatus?.stage ?? "Downloading from Google Drive…"
    }

    private var bannerTitle: String {
        if let status = pipelineStatus {
            return status.stage.replacingOccurrences(of: "…", with: "")
        }
        if isSyncing { return "Downloading from Google Drive" }
        if let (done, total) = progressValue {
            return "\(done) of \(total) Submissions Graded"
        }
        switch queuePhase {
        case .idle:
            return reviewedCount == assignment.submissions.count && !assignment.submissions.isEmpty
                ? "All Submissions Reviewed"
                : "Marking Engine Ready"
        default:
            return "Marking"
        }
    }

    private var isMarkingPhase: Bool {
        if isPreparing { return true }
        if case .marking = queuePhase { return true }
        return false
    }

    private var bannerSubtitle: String {
        if let status = pipelineStatus {
            let reading = assignment.schemeStatus == .extracting
            if status.isDeterminate {
                return reading
                    ? "\(status.done) of \(status.total) papers downloaded — the marking scheme is being read at the same time."
                    : "\(status.done) of \(status.total) papers downloaded — the rubric starts by itself when they are all here."
            }
            return reading
                ? "Downloading the papers and reading the marking scheme at the same time."
                : "Working through the papers. The rubric starts by itself; nothing to tap."
        }
        if isSyncing {
            return "Checking the folder for new and changed papers…"
        }
        if isMarkingPhase { return "Analyzing papers and placing rubric marks in real time." }
        if case .paused = queuePhase { return "Paused — resume whenever you're ready." }
        if assignment.hasPendingSchemeQuestions,
           let count = assignment.schemeClarification?.questions.count {
            return "The AI has \(count) \(count == 1 ? "question" : "questions") about the marking scheme before marking starts."
        }
        switch assignment.schemeStatus {
        case .extracting: return "Reading the marking scheme…"
        case .ready, .needsConfirmation:
            return "\(assignment.questionSpecs.count) questions · \(reviewedCount) of \(assignment.submissions.count) reviewed"
        case .draft:
            return "Setting the rubric up automatically."
        }
    }

    private var phaseChip: some View {
        let (label, dot): (String, Color) = {
            if isPreparing { return ("Working", MAColor.secondaryFixed) }
            switch queuePhase {
            case .marking: return ("Active", MAColor.secondaryFixed)
            case .paused: return ("Paused", MAColor.tertiaryFixedDim)
            case .idle: return ("Idle", MAColor.onPrimaryContainer)
            }
        }()
        return HStack(spacing: 6) {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .opacity(isMarkingPhase ? (phasePulsing ? 1 : 0.35) : 1)
                .animation(
                    isMarkingPhase
                        ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                        : nil,
                    value: phasePulsing
                )
            Text(label)
                .font(.maLabelSM)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(MAColor.onPrimary)
        .background(MAColor.surfaceLowest.opacity(0.15), in: Capsule())
        .onAppear { phasePulsing = true }
    }

    @State private var phasePulsing = false

    private func progressBar(done: Int, total: Int) -> some View {
        // The rail and the fill used to be two near-identical navies
        // (#4C5F8C-ish on #495C93), so 88% looked like an empty bar. White on
        // a recessed white wash reads as a bar at a glance, and matches the
        // Pause button sitting under it.
        let fraction = min(max(Double(done) / Double(max(total, 1)), 0), 1)
        let percent = Int((fraction * 100).rounded())
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(MAColor.onPrimary.opacity(0.18))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [MAColor.onPrimary, MAColor.secondaryFixed],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fraction > 0 ? max(10, width * fraction) : 0)
                        .shadow(color: MAColor.onPrimary.opacity(0.3), radius: 4, x: 0, y: 0)
                }
            }
            .frame(height: 10)
            .animation(MASpring.resolved(.settle, reduceMotion: reduceMotion), value: fraction)
            HStack {
                Text(isPreparing
                     ? "\(done) of \(total) papers"
                     : "\(percent)% completed")
                Spacer()
                Text(isPreparing
                     ? "\(max(total - done, 0)) left to download"
                     : "\(max(total - done, 0)) remaining")
            }
            .font(.maCaption.monospacedDigit())
            .foregroundStyle(MAColor.onPrimaryContainer)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPreparing ? "Download progress" : "Marking progress")
        .accessibilityValue(isPreparing
            ? "\(done) of \(total) papers downloaded"
            : "\(percent) percent, \(done) of \(total) submissions graded")
        .accessibilityIdentifier("markingProgressBar")
    }

    private var progressValue: (Int, Int)? {
        if let status = pipelineStatus, status.isDeterminate {
            return (status.done, status.total)
        }
        if let syncProgress, syncProgress.total > 0 {
            return syncProgress
        }
        switch queuePhase {
        case .marking(let done, let total), .paused(let done, let total):
            return (done, total)
        case .idle:
            return nil
        }
    }

    /// Banner control button: solid surface for Pause (guidelines' white
    /// tactile button), glassy for Resume/Start on the navy container.
    @ViewBuilder
    private var markingControl: some View {
        if isPreparing {
            // Deliberately not a button: the rubric extraction starts by
            // itself the moment the papers are in. Nothing here for the
            // teacher to press, and nothing to press twice.
            HStack(spacing: 8) {
                InkSettleDots(color: MAColor.onPrimaryContainer, size: 5)
                Text(preparingLabel)
                    .font(.maLabelMD)
                    .lineLimit(1)
            }
            .foregroundStyle(MAColor.onPrimaryContainer)
            .frame(maxWidth: 320, alignment: .center)
            .padding(.vertical, 11)
            .background(
                MAColor.surfaceLowest.opacity(0.12),
                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(preparingLabel)
            .accessibilityIdentifier("preparingControl")
        } else {
            switch queuePhase {
            case .marking:
                bannerButton(
                    "Pause Marking", symbol: "pause.fill",
                    bg: MAColor.surface, fg: MAColor.primary,
                    id: "markingControl"
                ) {
                    Task { await MarkingQueueActor.shared.pause() }
                }
            case .paused(let done, let total):
                bannerButton(
                    "Resume (\(total - done) left)", symbol: "play.fill",
                    bg: MAColor.surfaceLowest.opacity(0.2), fg: MAColor.onPrimary,
                    id: "markingControl"
                ) {
                    startMarking()
                }
            case .idle:
                if assignment.hasPendingSchemeQuestions,
                   let count = assignment.schemeClarification?.questions.count {
                    bannerButton(
                        "Answer \(count) Scheme \(count == 1 ? "Question" : "Questions")",
                        symbol: "questionmark.bubble.fill",
                        bg: MAColor.surface, fg: MAColor.primary,
                        id: "answerSchemeQuestions"
                    ) {
                        showingSchemeQuestions = true
                    }
                } else if needsCropSetup {
                    // Question-by-question marking is framed by the teacher's
                    // own rectangles. Until every row has one, marking would
                    // be guessing again — so this is the only button.
                    bannerButton(
                        "Set Up Question Crops", symbol: "crop",
                        bg: MAColor.surfaceLowest.opacity(0.2), fg: MAColor.onPrimary,
                        id: "markingControl"
                    ) {
                        showingCropSetup = true
                    }
                } else if assignment.schemeStatus == .ready && queuedCount > 0 {
                    bannerButton(
                        "Mark \(queuedCount) Queued", symbol: "play.fill",
                        bg: MAColor.surfaceLowest.opacity(0.2), fg: MAColor.onPrimary,
                        id: "markingControl"
                    ) {
                        startMarking()
                    }
                }
            }
        }
    }

    private func bannerButton(
        _ title: String, symbol: String, bg: Color, fg: Color, id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.maLabelMD)
                .foregroundStyle(fg)
                .frame(maxWidth: 320, alignment: .center)
                .padding(.vertical, 11)
                .background(bg, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
        }
        .buttonStyle(.pressable)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(id)
    }

    /// Refresh + more, fused into one floating L2 capsule — a designed
    /// control cluster instead of two bare toolbar glyphs.
    private var actionCluster: some View {
        HStack(spacing: 2) {
            refreshButton
                .frame(width: 36, height: 36)
            Rectangle()
                .fill(MAColor.paperEdge)
                .frame(width: 1, height: 16)
            detailMenu
        }
        .padding(4)
        .background(MAColor.surfaceLowest, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.paperEdge, lineWidth: 1)
        }
        .maElevation(.floating)
    }

    private var detailMenu: some View {
        Menu {
            Button {
                editingDetails = true
            } label: {
                Label("Edit Details", systemImage: "pencil")
            }
            Menu {
                ForEach(MarkingMode.allCases) { mode in
                    Button {
                        guard assignment.markingMode != mode else { return }
                        assignment.markingMode = mode
                        try? modelContext.save()
                        MAHaptic.fire(.light)
                    } label: {
                        Label(
                            mode.title,
                            systemImage: assignment.markingMode == mode ? "checkmark" : mode.symbol
                        )
                    }
                }
            } label: {
                Label("Marking Order", systemImage: assignment.markingMode.symbol)
            }
            Divider()
            if assignment.driveSubmissionsFolderId == nil {
                Button {
                    showingDrivePicker = true
                } label: {
                    Label("Link Drive Folder…", systemImage: "externaldrive.badge.icloud")
                }
            } else {
                Button(role: .destructive) {
                    assignment.driveSubmissionsFolderId = nil
                    assignment.driveSubmissionsFolderName = nil
                    assignment.driveMarkedFolderId = nil
                } label: {
                    Label("Unlink Drive Folder", systemImage: "unlink")
                }
            }
            Divider()
            Menu {
                Button {
                    exportCSV()
                } label: {
                    Label("Marks CSV", systemImage: "tablecells")
                }
                Button {
                    exportZip()
                } label: {
                    Label("Marked PDFs (.zip)", systemImage: "doc.badge.arrow.up")
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            Button {
                showingCropSetup = true
            } label: {
                Label("Question Crops", systemImage: "crop")
            }
            // Reachable even when the class has no bookmarks yet, so the
            // screen (and its empty-state hint) can be found before the first
            // one is made.
            Button {
                showingBookmarkCrops = true
            } label: {
                Label("Bookmarks", systemImage: "bookmark")
            }
            .accessibilityIdentifier("viewBookmarks")
            Divider()
            Button(role: .destructive) {
                shell.requestDelete(.assignment(assignment))
            } label: {
                Label("Delete Assignment", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .accessibilityIdentifier("detailMenu")
    }

    private var refreshButton: some View {
        Button {
            Task { await runRefresh() }
        } label: {
            if isSyncing {
                InkSettleDots(color: MAColor.primary, size: 5)
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MAColor.primary)
            }
        }
        .buttonStyle(.plain)
        .disabled(isPreparing || assignment.driveSubmissionsFolderId == nil)
        .accessibilityLabel("Refresh from Google Drive")
        .accessibilityIdentifier("refreshButton")
    }

    // MARK: Master documents (local replacement fallback)

    private var masterDocsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Master Documents")
                .font(.maLabelSM)
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(MAColor.onSurfaceVariant)
            HStack(spacing: 14) {
                MasterDocCard(
                    title: "Blank Version",
                    symbol: "doc.plaintext",
                    isAdded: assignment.blankPaperRelativePath != nil,
                    pageCount: assignment.blankPaperPageCount,
                    thumbnailRelativePath: assignment.blankPaperRelativePath.map { path in
                        path.replacingOccurrences(of: "blank_paper.pdf", with: "page_0.jpg")
                    },
                    isBusy: importingDoc == .blankPaper
                ) {
                    pickingBlankPaper = true
                }
                MasterDocCard(
                    title: "Marking Scheme",
                    symbol: "checklist",
                    isAdded: assignment.schemeRelativePath != nil,
                    pageCount: nil,
                    thumbnailRelativePath: assignment.schemeRelativePath.map { path in
                        path.replacingOccurrences(of: "scheme.pdf", with: "page_0.jpg")
                    },
                    isBusy: importingDoc == .scheme
                ) {
                    pickingScheme = true
                }
            }
        }
    }

    // MARK: Rubric state

    @ViewBuilder
    private var rubricStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                switch assignment.schemeStatus {
                case .extracting:
                    AIThinkingRow(message: "Reading the marking scheme…")
                case .needsConfirmation:
                    if assignment.hasPendingSchemeQuestions,
                       let count = assignment.schemeClarification?.questions.count {
                        Button {
                            showingSchemeQuestions = true
                        } label: {
                            Label("Answer Questions (\(count))", systemImage: "questionmark.bubble.fill")
                                .font(.maLabelMD)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MAColor.primary)
                        .accessibilityIdentifier("answerSchemeQuestionsStrip")

                        Button {
                            openMarkingSetup(.rubric)
                        } label: {
                            Label("Review Rubric", systemImage: "list.bullet.rectangle")
                                .font(.maBodyMD)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            openMarkingSetup(.rubric)
                        } label: {
                            Label("Review Rubric", systemImage: "list.bullet.rectangle")
                            .font(.maLabelMD)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MAColor.primary)
                    }
                case .ready:
                    Button {
                        openMarkingSetup(.rubric)
                    } label: {
                        Label("Review Rubric", systemImage: "list.bullet.rectangle")
                            .font(.maBodyMD)
                    }
                    .buttonStyle(.bordered)
                case .draft:
                    HStack(spacing: 10) {
                        Label("\(assignment.questionSpecs.count) questions · rubric not extracted", systemImage: "sparkles")
                            .font(.maBodySM)
                            .foregroundStyle(MAColor.onSurfaceVariant)
                        if assignment.lastPipelineError != nil {
                            Button {
                                retryRubric()
                            } label: {
                                Label("Retry", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("retryRubric")
                        }
                    }
                }
                Button {
                    openMarkingSetup(.boxes)
                } label: {
                    Label("Edit Boxes", systemImage: "rectangle.dashed")
                        .font(.maBodySM)
                }
                .buttonStyle(.bordered)
                .disabled(scoreBoxEditorPages.isEmpty)
                // Distinct from the canvas's own button: both are on screen
                // at once when a paper is open.
                .accessibilityIdentifier("editScoreBoxesFromAssignment")
                Spacer()
                if reviewedCount > 0 {
                    Text(averageScoreText)
                        .font(.maScore(14))
                        .foregroundStyle(MAColor.primary)
                    Text("\(reviewedCount) of \(assignment.submissions.count) reviewed")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }
            }
            if let error = assignment.lastPipelineError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onErrorContainer)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MAColor.errorContainer, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var averageScoreText: String {
        let reviewed = assignment.submissions.filter { $0.status == .reviewed || $0.status == .exported }
        let average = reviewed.map(\.totalFinalMark).reduce(0, +) / Double(reviewed.count)
        // A rubric that never arrived leaves the maximum unknown; showing
        // "Avg 24 / 0" would read as a bug rather than as a missing scheme.
        guard assignment.maxTotal > 0 else { return "Avg \(Format.mark(average))" }
        return "Avg \(Format.score(average, max: assignment.maxTotal))"
    }

    // MARK: Score-box layout

    /// The pages the box editor draws on.
    ///
    /// The boxes belong to the paper, not to one student, so any student with
    /// rendered pages frames the same sheet. Sorted by name so the editor opens
    /// on the same pages every time.
    private var scoreBoxEditorPages: [ReviewPage] {
        let submissions = assignment.submissions.sorted { $0.studentName < $1.studentName }
        guard let student = submissions.first(where: { !$0.pages.isEmpty }) else { return [] }
        let layouts = assignment.scoreBoxLayouts
        let resultsByPage = Dictionary(grouping: student.results, by: \.pageIndex)
        let bookmarksByPage = Dictionary(grouping: student.bookmarks, by: \.pageIndex)
        return student.pages
            .sorted { $0.pageIndex < $1.pageIndex }
            .map { page in
                ReviewPage(
                    page: page,
                    results: resultsByPage[page.pageIndex] ?? [],
                    bookmarks: bookmarksByPage[page.pageIndex] ?? [],
                    scoreBoxCustomization: layouts[page.pageIndex] ?? .init(),
                    studentLabel: student.studentName
                )
            }
    }

    /// Same contract as the canvas: an edited page is marked as having a
    /// teacher layout so a later export does not quietly re-place it.
    private func openMarkingSetup(_ pane: MarkingSetupView.Pane) {
        markingSetupRequest = MarkingSetupRequest(pane: pane)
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

    // MARK: Marking entry points

    private var orderedSpecs: [QuestionSpec] {
        assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func decidedCount(for refs: [String]) -> Int {
        assignment.submissions.reduce(0) { total, submission in
            let done = refs.allSatisfy { ref in
                submission.results.first { $0.questionRef == ref }?.hasDecidedMark == true
            }
            return total + (done ? 1 : 0)
        }
    }

    /// One way into the feed, matching what the feed marks: a teacher's crop
    /// when the areas are drawn, a rubric row when they are not.
    private struct MarkEntry: Identifiable {
        let id: String
        let label: String
        let title: String
        let refs: [String]
        let maxMark: Double
    }

    private var markingEntries: [MarkEntry] {
        if assignment.usesCropFeed {
            return assignment.crops.map { crop in
                let refs = assignment.orderedRefs(for: crop)
                let specs = refs.compactMap { ref in
                    assignment.questionSpecs.first { $0.questionRef == ref }
                }
                return MarkEntry(
                    id: crop.id.uuidString,
                    label: crop.label,
                    title: refs.map(QuestionRef.display).joined(separator: " · "),
                    refs: refs,
                    maxMark: specs.reduce(0) { $0 + $1.maxMark }
                )
            }
        }
        return orderedSpecs.map { spec in
            MarkEntry(
                id: spec.id.uuidString,
                label: QuestionRef.display(spec.questionRef),
                title: spec.questionText,
                refs: [spec.questionRef],
                maxMark: spec.maxMark
            )
        }
    }

    /// Two ways into marking, side by side on the homework page: the whole
    /// paper for one student, or one question's answer from every student.
    /// The feed's cards jump straight to their section.
    @ViewBuilder
    private func markingEntrySection(_ submissions: [Submission]) -> some View {
        if let first = submissions.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("Mark")
                        .font(.maHeadlineSM)
                        .foregroundStyle(MAColor.onSurface)
                    Text(assignment.usesCropFeed
                         ? "the whole paper, or one of your areas across the class"
                         : "the whole paper, or one question across the class")
                        .font(.maBodySM)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                    Spacer(minLength: 0)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        Button {
                            openWorkspace(first, entry: .wholePaper)
                        } label: {
                            fullPaperEntryCard(studentCount: submissions.count)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityIdentifier("entry-fullPaper")

                        ForEach(markingEntries) { entry in
                            Button {
                                openWorkspace(
                                    first,
                                    entry: .questionFeed(
                                        questionRef: entry.refs.first ?? entry.label
                                    )
                                )
                            } label: {
                                questionEntryCard(entry)
                            }
                            .buttonStyle(.pressable)
                            .accessibilityIdentifier("entry-question-\(entry.label)")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func fullPaperEntryCard(studentCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MAColor.onPrimary)
                    .frame(width: 30, height: 30)
                    .background(MAColor.primary, in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MAColor.outline)
            }
            Text("Full Paper")
                .font(.maLabelMD)
                .foregroundStyle(MAColor.onSurface)
            Text("\(studentCount) students · one paper at a time")
                .font(.maCaption)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .lineLimit(1)
        }
        .frame(width: 186, alignment: .leading)
        .padding(12)
        .background(MAColor.surfaceLowest, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.outlineVariant.opacity(0.4), lineWidth: 0.5)
        }
    }

    private func questionEntryCard(_ entry: MarkEntry) -> some View {
        let decided = decidedCount(for: entry.refs)
        let total = max(assignment.submissions.count, 1)
        let fraction = Double(decided) / Double(total)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(entry.label)
                    .font(.maScore(12).monospacedDigit())
                    .foregroundStyle(MAColor.onPrimary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(MAColor.primary, in: Capsule())
                Spacer(minLength: 0)
                Text("\(Format.mark(entry.maxMark)) marks")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Text(entry.title)
                .font(.maLabelSM)
                .foregroundStyle(MAColor.onSurface)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(MAColor.surfaceContainer)
                    Capsule()
                        .fill(MAColor.primary)
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 4)
            Text("\(decided) of \(assignment.submissions.count) decided")
                .font(.maCaption)
                .foregroundStyle(MAColor.onSurfaceVariant)
        }
        .frame(width: 186, height: 112, alignment: .topLeading)
        .padding(12)
        .background(MAColor.surfaceLowest, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.outlineVariant.opacity(0.4), lineWidth: 0.5)
        }
    }

    // MARK: Review bookmarks

    private func bookmarkSection(
        _ bookmarkRows: [(submission: Submission, bookmark: BookmarkRect)]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill")
                    .font(.footnote)
                    .foregroundStyle(MABookmark.ink)
                Text("Review Bookmarks")
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                Text("· areas to revisit")
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                Spacer(minLength: 8)
                Button {
                    showingBookmarkCrops = true
                } label: {
                    HStack(spacing: 3) {
                        Text("View all")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.primary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("viewAllBookmarkCrops")
            }
            VStack(spacing: 0) {
                ForEach(Array(bookmarkRows.enumerated()), id: \.element.1.id) { index, row in
                    bookmarkRow(row)
                    if index < bookmarkRows.count - 1 {
                        Divider().overlay(MAColor.hairline)
                    }
                }
            }
            .background(MAColor.surfaceLowest)
            .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                    .strokeBorder(MAColor.hairline, lineWidth: 0.5)
            }
            .shadow(color: MAShadow.tint.opacity(0.06), radius: 4, x: 0, y: 2)
            .id(bookmarkRevision)
        }
    }

    private func bookmarkRow(_ row: (submission: Submission, bookmark: BookmarkRect)) -> some View {
        Button {
            openWorkspace(
                row.submission,
                entry: .wholePaper,
                focusPage: row.bookmark.pageIndex
            )
        } label: {
            HStack(spacing: 12) {
                BookmarkPageThumb(
                    relativePath: row.submission.pages
                        .first(where: { $0.pageIndex == row.bookmark.pageIndex })?
                        .imageRelativePath
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.submission.studentName)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text("Page \(row.bookmark.pageIndex + 1) · \(Format.date(row.bookmark.createdAt))")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }
                Spacer()
                if !row.bookmark.note.isEmpty {
                    Text(row.bookmark.note)
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .lineLimit(1)
                }
                Image(systemName: "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(MABookmark.ink)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: Submissions

    /// A bookmark row's page image, decoded at the 34×44 pt it draws.
    private struct BookmarkPageThumb: View {
        let relativePath: String?

        @State private var image: UIImage?

        var body: some View {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 44)
                } else {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 44)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
            .task(id: relativePath) {
                guard let relativePath else { return }
                image = await PDFProcessingService.shared.thumbnail(
                    relativePath: relativePath,
                    maxPixelSize: 44 * UIScreen.main.scale
                )
            }
        }
    }

    /// Queue filter pills from the guidelines (All / Needs Review / Marking / Queued).
    private enum SubmissionFilter: CaseIterable, Identifiable {
        case all
        case needsReview
        case marking
        case queued
        case reviewed

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .needsReview: "Needs Review"
            case .marking: "Marking"
            case .queued: "Queued"
            case .reviewed: "Reviewed"
            }
        }

        func matches(_ submission: Submission) -> Bool {
            switch self {
            case .all: true
            case .needsReview: submission.status == .needsReview
            case .marking: submission.status == .marking
            case .queued: submission.status == .queued
            case .reviewed: submission.status == .reviewed || submission.status == .exported
            }
        }
    }

    @State private var submissionFilter: SubmissionFilter = .all

    private func submissionGrid(_ submissions: [Submission]) -> some View {
        let filtered = submissionFilter == .all
            ? submissions
            : submissions.filter(submissionFilter.matches)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Students")
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                Text("\(submissions.count)")
                    .font(.maLabelSM.monospacedDigit())
                    .foregroundStyle(MAColor.onSecondaryContainer)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(MAColor.secondaryContainer, in: Capsule())
            }
            HStack(spacing: 8) {
                ForEach(SubmissionFilter.allCases) { filter in
                    let isSelected = submissionFilter == filter
                    Button {
                        withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                            submissionFilter = filter
                        }
                    } label: {
                        Text(filter.title)
                            .font(.maLabelMD)
                            .foregroundStyle(isSelected ? MAColor.onPrimary : MAColor.onSurfaceVariant)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? MAColor.primary : MAColor.surfaceContainer,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.pressable)
                    .accessibilityIdentifier("filter-\(filter.title)")
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 158, maximum: 172), spacing: 18)],
                spacing: 24
            ) {
                ForEach(filtered) { submission in
                    Button {
                        openWorkspace(submission, entry: .wholePaper)
                    } label: {
                        SubmissionCard(submission: submission)
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }

    // MARK: Actions

    private func startMarking() {
        Task {
            await MarkingQueueActor.shared.processQueued(assignment: assignment, in: modelContext)
        }
    }

    /// Opens an assignment that was left half-built and moves it on without a
    /// button: sync the folder if it has never synced, then read the rubric.
    /// One attempt per visit — a provider that keeps failing must not turn
    /// every re-render into another request.
    private var needsCropSetup: Bool {
        assignment.markingMode == .perQuestion
            && assignment.blankPaperRelativePath != nil
            && !assignment.hasCompleteCropLayout
    }

    private func offerCropSetupIfNeeded() {
        guard needsCropSetup, !offeredCropSetup else { return }
        offeredCropSetup = true
        showingCropSetup = true
    }

    private func autoAdvanceIfNeeded() async {
        guard !autoAdvanceStarted else { return }
        autoAdvanceStarted = true
        guard pipelineStatus == nil, !isSyncing else { return }

        // A read that died with the app — or was killed mid-request — leaves
        // `.extracting` saved, and the screen sat on "Reading the marking
        // scheme…" with no way out. Nothing is running for this assignment,
        // so put it back to draft and let the retry below pick it up.
        if assignment.schemeStatus == .extracting,
           AssignmentPipelineMonitor.shared.status(for: assignment.id) == nil {
            assignment.schemeStatus = .draft
            try? modelContext.save()
        }

        if assignment.driveSubmissionsFolderId != nil, assignment.lastSyncedAt == nil {
            await runRefresh()
            return
        }
        if assignment.schemeStatus == .draft,
           assignment.blankPaperRelativePath != nil,
           assignment.schemeRelativePath != nil {
            await AssignmentImportPipeline.extractRubricAndStartMarking(
                assignment: assignment,
                in: modelContext
            )
        }
    }

    /// Re-runs the scheme read after a failure or a timeout.
    private func retryRubric() {
        guard assignment.blankPaperRelativePath != nil,
              assignment.schemeRelativePath != nil
        else { return }
        assignment.lastPipelineError = nil
        assignment.schemeStatus = .draft
        Task {
            await AssignmentImportPipeline.extractRubricAndStartMarking(
                assignment: assignment,
                in: modelContext
            )
        }
    }

    private func runRefresh() {
        isSyncing = true
        Task {
            defer {
                isSyncing = false
                syncProgress = nil
            }
            do {
                let result = try await AssignmentImportPipeline.refresh(
                    assignment: assignment,
                    in: modelContext,
                    progress: { done, total in
                        syncProgress = (done, total)
                    }
                )
                let summary = result.summary

                // The pull only brings work in. Push the marked folder back
                // out too, so papers or the whole folder deleted in Drive are
                // back after this tap.
                var restored = (uploaded: 0, failed: 0)
                var restoreError: String?
                do {
                    restored = try await MarkedPDFSyncService.shared.restoreMarkedFolder(
                        for: assignment,
                        progress: { done, total in
                            syncProgress = (done, total)
                        }
                    )
                } catch {
                    restoreError = error.localizedDescription
                }

                var message = "Synced: \(summary.downloaded) new, \(summary.updated) updated"
                if summary.unchanged > 0 {
                    message += ", \(summary.unchanged) unchanged"
                }
                if restored.uploaded > 0 {
                    message += " · restored \(restored.uploaded) PDFs"
                }
                if result.retried > 0 {
                    message += " · retried \(result.retried) failed"
                }
                let failureCount = summary.failed + restored.failed
                if failureCount > 0 {
                    message += " · \(failureCount) failed"
                }
                syncSummary = message
                syncError = restoreError
                MAHaptic.fire(failureCount == 0 && restoreError == nil ? .success : .warning)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    if syncSummary == message {
                        syncSummary = nil
                    }
                }
            } catch {
                syncError = error.localizedDescription
                MAHaptic.fire(.error)
            }
        }
    }

    private func handleDocPick(_ result: Result<URL, Error>, kind: AssignmentDocumentLoader.DocKind) {
        switch result {
        case .success(let url):
            importingDoc = kind
            Task {
                defer { importingDoc = nil }
                do {
                    _ = try await AssignmentDocumentLoader.importMasterDoc(from: url, kind: kind, assignment: assignment)
                    MAHaptic.fire(.success)
                } catch {
                    importError = error.localizedDescription
                    MAHaptic.fire(.error)
                }
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    private func exportCSV() {
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                let data = CSVExportService.csvData(for: assignment)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(CSVExportService.fileName(for: assignment))
                try data.write(to: url, options: .atomic)
                shareItems = [url]
                MAHaptic.fire(.light)
            } catch {
                syncError = error.localizedDescription
            }
        }
    }

    private func exportZip() {
        isExporting = true
        exportProgress = (0, 0)
        Task {
            defer {
                isExporting = false
                exportProgress = nil
            }
            do {
                let result = try await ExportService.exportAll(for: assignment) { done, total in
                    Task { @MainActor in
                        exportProgress = (done, total)
                    }
                }
                shareItems = [result.zipURL]
                MAHaptic.fire(.success)
            } catch {
                syncError = error.localizedDescription
            }
        }
    }

}

// MARK: - Master document card

struct MasterDocCard: View {
    let title: String
    let symbol: String
    let isAdded: Bool
    var pageCount: Int?
    var thumbnailRelativePath: String?
    var isBusy: Bool = false
    let action: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if isBusy {
                        AILoaderView(style: .dots)
                            .frame(width: 52, height: 66)
                    } else if let thumbnail {
                        // Miniature of the same 3:4 paper stack as the cards.
                        PaperGlyphView(image: thumbnail, width: 48)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(isAdded ? MAColor.primary : MAColor.onSurfaceVariant)
                            .frame(width: 48, height: 64)
                            .background(
                                isAdded ? MAColor.secondaryContainer : MAColor.surfaceContainer,
                                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                            )
                    }
                }
                .frame(height: 66)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text(statusText)
                        .font(.maCaption)
                        .foregroundStyle(isAdded ? MAColor.primary : MAColor.onSurfaceVariant)
                }
                Spacer(minLength: 0)
                Image(systemName: isAdded ? "checkmark.circle.fill" : "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isAdded ? MAColor.surfaceTint : MAColor.outline)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MAColor.surfaceLowest)
            .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                    .strokeBorder(MAColor.hairline, lineWidth: 0.5)
            }
            .shadow(color: MAShadow.tint.opacity(0.06), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.pressable)
        .task(id: thumbnailRelativePath) {
            guard !isBusy, let thumbnailRelativePath else { return }
            thumbnail = await PDFProcessingService.shared.thumbnail(
                relativePath: thumbnailRelativePath,
                // PaperGlyphView(width: 48) draws a 48×64 pt sheet.
                maxPixelSize: 64 * UIScreen.main.scale
            )
        }
    }

    private var statusText: String {
        if let pageCount, pageCount > 0 {
            return "\(pageCount) page\(pageCount == 1 ? "" : "s")"
        }
        return isAdded ? "Added" : "Choose PDF"
    }
}

// MARK: - Submission card

/// Goodnotes-style card: the student's actual first page, name, and status.
struct SubmissionCard: View {
    let submission: Submission

    @State private var thumbnail: UIImage?

    private var maxTotal: Double {
        submission.assignment?.maxTotal ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageThumbnail
                // Decoded straight to card size: this grid shows one card per
                // student, and a full 1600 px page decode per card is what made
                // opening an assignment stall on a class of thirty.
                // Keyed on the page set: a paper still importing gains its
                // first page after this card exists.
                .task(id: "\(submission.id)-\(submission.pages.count)") {
                    guard let path = submission.pages
                        .sorted(by: { $0.pageIndex < $1.pageIndex })
                        .first?.imageRelativePath
                    else { return }
                    thumbnail = await PDFProcessingService.shared.thumbnail(
                        relativePath: path,
                        maxPixelSize: 128 * 4 / 3 * UIScreen.main.scale
                    )
                }

            VStack(alignment: .leading, spacing: 6) {
                Text(submission.studentName)
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier("submission-\(submission.studentName)")

                HStack {
                    StatusChip(status: submission.status)
                    Spacer()
                    if submission.status == .reviewed || submission.status == .exported {
                        // Score only: the paper's total is already on the
                        // assignment header, and "31.5 / 35" wraps on a card
                        // this narrow. The bare number reads at a glance.
                        Text(Format.mark(submission.liveTotal))
                            .font(.maScore(13))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(MAColor.onSecondaryFixed)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(MAColor.secondaryFixedDim.opacity(0.4), in: Capsule())
                            .accessibilityLabel("\(Format.mark(submission.liveTotal)) marks")
                            .accessibilityIdentifier("submissionScore-\(submission.studentName)")
                    }
                }
            }
        }
    }

    /// The student's first page as a 3:4 paper stack, bookmark count riding
    /// its bottom corner — same file icon language as the library cards.
    private var pageThumbnail: some View {
        PaperGlyphView(
            image: thumbnail,
            width: 128
        )
        .overlay(alignment: .bottomTrailing) {
            if !submission.bookmarks.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "bookmark.fill")
                    Text("\(submission.bookmarks.count)")
                }
                .font(.maLabelSM)
                .foregroundStyle(MAColor.inverseOnSurface)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(MAColor.inverseSurface.opacity(0.8), in: Capsule())
                .padding(2)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Marking workspace cover

/// The marking canvas, presented full screen over the library.
///
/// It keeps its own navigation stack so the compact top bar (student switcher,
/// review pill, reference toggle) is unchanged; only the back chevron is ours,
/// because a cover has no stack to pop.
private struct WorkspaceCover: View {
    @Environment(\.dismiss) private var dismiss

    let assignment: Assignment
    let launch: WorkspaceLaunch

    var body: some View {
        NavigationStack {
            MarkingWorkspaceView(
                assignment: assignment,
                startSubmission: launch.submission,
                focusPage: launch.focusPage,
                entry: launch.entry
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("workspaceBack")
                }
            }
        }
    }
}

import PDFKit
import SwiftData
import SwiftUI

/// Goodnotes "Documents" home: header with a New button, class-folder cards,
/// and assignment cards with real paper thumbnails.
struct DocumentsHomeView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var shell: LibraryShellModel
    @Query(sort: [SortDescriptor(\ClassFolder.sortOrder), SortDescriptor(\ClassFolder.createdAt)])
    private var classFolders: [ClassFolder]
    @Query(sort: [SortDescriptor(\Assignment.createdAt, order: .reverse)])
    private var assignments: [Assignment]

    @Binding var newClassPresented: Bool
    @State private var wizardFolder: ClassFolder?
    @State private var folderToEdit: ClassFolder?
    @State private var assignmentToEdit: Assignment?
    /// Bumped on bookmark store changes — the assignment cards show bookmark
    /// count capsules, and relationship-array mutations from the workspace
    /// don't invalidate this view's Observation on their own.
    @State private var bookmarkRevision = 0

    // Format menu choices, remembered between launches.
    @AppStorage("libraryLayout") private var layoutRaw = LibraryLayout.grid.rawValue
    @AppStorage("librarySortField") private var sortFieldRaw = LibrarySortField.dateCreated.rawValue
    @AppStorage("librarySortAscending") private var sortAscending = false

    // Select Items mode.
    @State private var selecting = false
    @State private var selectedFolders: Set<UUID> = []
    @State private var selectedAssignments: Set<UUID> = []

    private var layout: LibraryLayout {
        LibraryLayout(rawValue: layoutRaw) ?? .grid
    }

    private var sortField: LibrarySortField {
        LibrarySortField(rawValue: sortFieldRaw) ?? .dateCreated
    }

    private var looseAssignments: [Assignment] {
        assignments.filter { $0.classFolder == nil }
    }

    /// The shelf: every class folder, quick-jump cards.
    /// The stream below: every assignment in the chosen order — the App-Store
    /// "everything one tap away" home.
    private var recentWork: [Assignment] {
        assignments.sorted { lhs, rhs in
            let order = compare(lhs, rhs)
            if order == .orderedSame {
                return lhs.createdAt > rhs.createdAt
            }
            return sortAscending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private func compare(_ lhs: Assignment, _ rhs: Assignment) -> ComparisonResult {
        switch sortField {
        case .dateCreated:
            return lhs.createdAt.compare(rhs.createdAt)
        case .lastModified:
            let lhsDate = lhs.lastSyncedAt ?? lhs.createdAt
            let rhsDate = rhs.lastSyncedAt ?? rhs.createdAt
            return lhsDate.compare(rhsDate)
        case .name:
            return lhs.title.localizedStandardCompare(rhs.title)
        case .type:
            let lhsType = lhs.classFolder?.name ?? ""
            let rhsType = rhs.classFolder?.name ?? ""
            return lhsType.localizedStandardCompare(rhsType)
        }
    }

    var body: some View {
        // One sort per pass: the header count and both layouts read this array.
        let work = recentWork
        Group {
            if classFolders.isEmpty && assignments.isEmpty {
                VStack(spacing: 6) {
                    EmptyStateView(
                        symbol: "doc.on.doc",
                        title: "Welcome to Mark Assist",
                        message: "Upload student work, the blank version, and the marking scheme to your Google Drive, then tap New to add work.",
                        actionTitle: "New Class Folder",
                        action: { newClassPresented = true }
                    )
                    // EmptyStateView fills its pane by design; shrink it to its
                    // content so the demo button sits under the primary action
                    // instead of sliding off the bottom edge.
                    .fixedSize(horizontal: false, vertical: true)

                    // An Apple reviewer has no school account. One tap opens a
                    // complete, offline sample class — and the sidebar banner
                    // is the way back out.
                    Button {
                        DemoMode.start(in: modelContext.container)
                        MAHaptic.fire(.light)
                    } label: {
                        Text("Explore a Sample Class")
                            .font(.maLabelMD)
                            .foregroundStyle(MAColor.primary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(MAColor.surfaceLowest, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(MAColor.outlineVariant, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.pressable)
                    .accessibilityIdentifier("startDemo")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !classFolders.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionHeader("Classes", count: classFolders.count)
                                    .padding(.horizontal, 28)
                                if layout == .grid {
                                    // The shelf scrolls edge-to-edge; its inner
                                    // padding aligns cards with the page margins.
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        LazyHStack(alignment: .top, spacing: 18) {
                                            ForEach(Array(classFolders.enumerated()), id: \.element.id) { index, folder in
                                                folderGridItem(folder)
                                                    .staggeredAppear(index: index)
                                            }
                                        }
                                        .padding(.horizontal, 28)
                                        .padding(.vertical, 4)
                                    }
                                } else {
                                    LazyVStack(spacing: 10) {
                                        ForEach(classFolders) { folder in
                                            folderListRow(folder)
                                        }
                                    }
                                    .padding(.horizontal, 28)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader("Recent Work", count: work.count)
                                .padding(.horizontal, 28)
                            if layout == .grid {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 168, maximum: 184), spacing: 22)],
                                    spacing: 28
                                ) {
                                    ForEach(Array(work.enumerated()), id: \.element.id) { index, assignment in
                                        assignmentCell(assignment)
                                            .staggeredAppear(index: index)
                                    }
                                }
                                .padding(.horizontal, 28)
                            } else {
                                LazyVStack(spacing: 10) {
                                    ForEach(work) { assignment in
                                        assignmentListRow(assignment)
                                    }
                                }
                                .padding(.horizontal, 28)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 32)
                }
            }
        }
        .background(MAColor.surface)
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkStoreChanged)) { _ in
            bookmarkRevision += 1
        }
        .navigationTitle("Documents")
        .toolbar {
            // The sidebar panel carries its own collapse control — offer the
            // toolbar toggle only while the panel is hidden.
            ToolbarItem(placement: .topBarLeading) {
                if !shell.sidebarVisible {
                    Button {
                        withAnimation(MASpring.resolved(.default, reduceMotion: false)) {
                            shell.sidebarVisible = true
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("Show Sidebar")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    LibraryFormatButton(
                        layout: Binding(
                            get: { layout },
                            set: { layoutRaw = $0.rawValue }
                        ),
                        sortField: Binding(
                            get: { sortField },
                            set: { sortFieldRaw = $0.rawValue }
                        ),
                        ascending: $sortAscending,
                        onSelectItems: startSelecting
                    )
                    newMenu
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                LibrarySelectionBar(
                    count: selectionCount,
                    onSelectAll: selectAll,
                    onDelete: deleteSelection,
                    onDone: endSelecting
                )
            }
        }
        .onChange(of: shell.deleteRequest == nil) { _, isNil in
            // The confirmation finished (deleted or cancelled): leave Select
            // mode rather than leaving cards selected against new data.
            if isNil, selecting {
                endSelecting()
            }
        }
        .sheet(item: $wizardFolder) { folder in
            NewAssignmentWizardSheet(folder: folder)
        }
        .sheet(item: $folderToEdit) { folder in
            NewClassSheet(editing: folder)
        }
        .sheet(item: $assignmentToEdit) { assignment in
            AssignmentEditorSheet(mode: .edit(assignment))
        }
    }

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.maHeadlineSM)
                .foregroundStyle(MAColor.onSurface)
            if let count {
                Text("\(count)")
                    .font(.maLabelSM.monospacedDigit())
                    .foregroundStyle(MAColor.onSecondaryContainer)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(MAColor.secondaryContainer, in: Capsule())
            }
        }
    }

    /// "+ New" — App-Store-badge anatomy: a white coin carrying the plus
    /// inside the navy capsule. Menu: class folder + Add Work per class.
    private var newMenu: some View {
        Menu {
            Button {
                newClassPresented = true
            } label: {
                Label("New Class Folder", systemImage: "folder.badge.plus")
            }
            if !classFolders.isEmpty {
                Section("Add Work") {
                    ForEach(classFolders) { folder in
                        Button {
                            wizardFolder = folder
                        } label: {
                            Label(folder.name, systemImage: "doc.badge.plus")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MAColor.primary)
                    .frame(width: 24, height: 24)
                    .background(MAColor.onPrimary, in: Circle())
                Text("New")
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onPrimary)
            }
            .padding(.leading, 5)
            .padding(.trailing, 15)
            .padding(.vertical, 5)
            .background(MAColor.primary, in: Capsule())
            .maElevation(.floating)
        }
        .accessibilityIdentifier("libraryNew")
    }

    // MARK: Cards

    private func folderGridItem(_ folder: ClassFolder) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if selecting {
                    Button {
                        toggle(folder)
                    } label: {
                        folderGlyph(folder)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        ClassGridView(folder: folder)
                    } label: {
                        folderGlyph(folder)
                    }
                    .buttonStyle(.pressable)
                    .hoverLift()
                }
            }
            .accessibilityIdentifier("folderCard-\(folder.name)")

            // The name under the card is the menu handle: tapping it opens
            // the class's actions.
            DocumentCaptionButton(
                title: folder.name,
                subtitle: folder.cardSubtitle,
                actions: folderActions(folder),
                accessibilityID: "folderActions-\(folder.name)"
            )
        }
        .frame(width: 160, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if selecting {
                LibrarySelectionBadge(isSelected: selectedFolders.contains(folder.id))
            }
        }
    }

    private func folderGlyph(_ folder: ClassFolder) -> some View {
        FolderGlyphView(
            color: Color(hex: folder.colorHex),
            hasPapers: !folder.assignments.isEmpty,
            height: 108
        )
    }

    private func assignmentCell(_ assignment: Assignment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if selecting {
                        Button {
                            toggle(assignment)
                        } label: {
                            assignmentGlyph(assignment)
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink {
                            AssignmentDetailGridView(assignment: assignment)
                        } label: {
                            assignmentGlyph(assignment)
                        }
                        .buttonStyle(.pressable)
                        .hoverLift()
                    }
                }
                .accessibilityIdentifier("assignmentCard-\(assignment.title)")

                favoriteButton(assignment)
            }

            DocumentCaptionButton(
                title: assignment.title,
                subtitle: assignment.cardSubtitle,
                actions: assignmentActions(assignment),
                accessibilityID: "assignmentActions-\(assignment.title)"
            )
        }
        .overlay(alignment: .topLeading) {
            if selecting {
                LibrarySelectionBadge(isSelected: selectedAssignments.contains(assignment.id))
            }
        }
    }

    private func assignmentGlyph(_ assignment: Assignment) -> some View {
        AssignmentPageGlyph(assignment: assignment, width: 144)
            .frame(maxWidth: .infinity)
    }

    // MARK: List rows

    private func folderListRow(_ folder: ClassFolder) -> some View {
        HStack(spacing: 12) {
            Group {
                if selecting {
                    Button {
                        toggle(folder)
                    } label: {
                        folderRowContent(folder)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        ClassGridView(folder: folder)
                    } label: {
                        folderRowContent(folder)
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("folderRow-\(folder.name)")

            if !selecting {
                DocumentActionsIconButton(title: folder.name, actions: folderActions(folder))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .cardStyle(radius: MARadius.md)
        .overlay(alignment: .topLeading) {
            if selecting {
                LibrarySelectionBadge(isSelected: selectedFolders.contains(folder.id))
            }
        }
    }

    private func folderRowContent(_ folder: ClassFolder) -> some View {
        HStack(spacing: 12) {
            MiniFolderGlyph(color: Color(hex: folder.colorHex), width: 34, height: 25)
            DocumentTitleBlock(title: folder.name, subtitle: folder.cardSubtitle)
            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }

    private func assignmentListRow(_ assignment: Assignment) -> some View {
        HStack(spacing: 12) {
            Group {
                if selecting {
                    Button {
                        toggle(assignment)
                    } label: {
                        assignmentRowContent(assignment)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        AssignmentDetailGridView(assignment: assignment)
                    } label: {
                        assignmentRowContent(assignment)
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("assignmentRow-\(assignment.title)")

            if !selecting {
                DocumentActionsIconButton(title: assignment.title, actions: assignmentActions(assignment))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .cardStyle(radius: MARadius.md)
        .overlay(alignment: .topLeading) {
            if selecting {
                LibrarySelectionBadge(isSelected: selectedAssignments.contains(assignment.id))
            }
        }
    }

    private func assignmentRowContent(_ assignment: Assignment) -> some View {
        HStack(spacing: 12) {
            AssignmentPageGlyph(assignment: assignment, width: 34)
            DocumentTitleBlock(title: assignment.title, subtitle: assignment.cardSubtitle)
            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }

    // MARK: Selection

    private var selectionCount: Int {
        selectedFolders.count + selectedAssignments.count
    }

    private func startSelecting() {
        selectedFolders = []
        selectedAssignments = []
        selecting = true
        MAHaptic.fire(.light)
    }

    private func endSelecting() {
        selecting = false
        selectedFolders = []
        selectedAssignments = []
    }

    private func toggle(_ folder: ClassFolder) {
        if selectedFolders.contains(folder.id) {
            selectedFolders.remove(folder.id)
        } else {
            selectedFolders.insert(folder.id)
        }
        MAHaptic.fire(.light)
    }

    private func toggle(_ assignment: Assignment) {
        if selectedAssignments.contains(assignment.id) {
            selectedAssignments.remove(assignment.id)
        } else {
            selectedAssignments.insert(assignment.id)
        }
        MAHaptic.fire(.light)
    }

    private func selectAll() {
        selectedFolders = Set(classFolders.map(\.id))
        selectedAssignments = Set(recentWork.map(\.id))
        MAHaptic.fire(.light)
    }

    private func deleteSelection() {
        let folders = classFolders.filter { selectedFolders.contains($0.id) }
        let assignments = recentWork.filter { selectedAssignments.contains($0.id) }
        guard !folders.isEmpty || !assignments.isEmpty else { return }
        shell.requestDelete(.selection(folders: folders, assignments: assignments))
    }

    // MARK: Document menus

    private func folderActions(_ folder: ClassFolder) -> [DocumentAction] {
        [
            DocumentAction(title: "Edit Class", systemImage: "paintpalette") {
                folderToEdit = folder
            },
            DocumentAction(title: "Delete Class Folder", systemImage: "trash", isDestructive: true) {
                shell.requestDelete(.folder(folder))
            }
        ]
    }

    private func assignmentActions(_ assignment: Assignment) -> [DocumentAction] {
        [
            DocumentAction(title: "Edit Details", systemImage: "pencil") {
                assignmentToEdit = assignment
            },
            DocumentAction(title: "Delete Assignment", systemImage: "trash", isDestructive: true) {
                shell.requestDelete(.assignment(assignment))
            }
        ]
    }

    private func favoriteButton(_ assignment: Assignment) -> some View {
        Button {
            assignment.isFavorite.toggle()
            MAHaptic.fire(.light)
        } label: {
            Image(systemName: assignment.isFavorite ? "star.fill" : "star")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(assignment.isFavorite ? MABookmark.ink : MAColor.onSurfaceVariant)
                .padding(7)
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle().strokeBorder(MAColor.hairline, lineWidth: 0.5)
                }
        }
        .buttonStyle(.plain)
        .padding(6)
        .accessibilityLabel(assignment.isFavorite ? "Remove Favorite" : "Add Favorite")
    }
}

/// Favorites: every starred assignment, across classes.
struct FavoritesView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var shell: LibraryShellModel
    @Query(sort: [SortDescriptor(\Assignment.createdAt, order: .reverse)])
    private var assignments: [Assignment]

    @Binding var newClassPresented: Bool
    @State private var assignmentToEdit: Assignment?
    /// Same bookmark-observation bump as the Documents home.
    @State private var bookmarkRevision = 0

    private var favorites: [Assignment] {
        assignments.filter(\.isFavorite)
    }

    var body: some View {
        // One filter per pass: the empty check and the grid read the same array.
        let starred = favorites
        Group {
            if starred.isEmpty {
                EmptyStateView(
                    symbol: "star",
                    title: "No Favorites",
                    message: "Star an assignment and it shows up here for quick access."
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 168, maximum: 184), spacing: 22)],
                        spacing: 28
                    ) {
                        ForEach(starred) { assignment in
                            VStack(alignment: .leading, spacing: 12) {
                                NavigationLink {
                                    AssignmentDetailGridView(assignment: assignment)
                                } label: {
                                    AssignmentPageGlyph(assignment: assignment, width: 144)
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.pressable)
                                .accessibilityIdentifier("assignmentCard-\(assignment.title)")

                                DocumentCaptionButton(
                                    title: assignment.title,
                                    subtitle: assignment.cardSubtitle,
                                    actions: [
                                        DocumentAction(title: "Edit Details", systemImage: "pencil") {
                                            assignmentToEdit = assignment
                                        },
                                        DocumentAction(title: "Delete Assignment", systemImage: "trash", isDestructive: true) {
                                            shell.requestDelete(.assignment(assignment))
                                        }
                                    ],
                                    accessibilityID: "assignmentActions-\(assignment.title)"
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 32)
                }
            }
        }
        .background(MAColor.surface)
        .navigationTitle("Favorites")
        .sheet(item: $assignmentToEdit) { assignment in
            AssignmentEditorSheet(mode: .edit(assignment))
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if !shell.sidebarVisible {
                    Button {
                        withAnimation(MASpring.resolved(.default, reduceMotion: false)) {
                            shell.sidebarVisible = true
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("Show Sidebar")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkStoreChanged)) { _ in
            bookmarkRevision += 1
        }
    }
}

// MARK: - Cards

/// Card subtitles stamp the newest paper's date for every class card on every
/// pass. The style is built once, not once per card.
private enum LibraryCardDate {
    static let style = Date.FormatStyle.dateTime.day().month().year()
}

/// Caption lines under the library cards. The card artwork is its own view so
/// it can be the navigation target while the caption stays a menu button.
extension ClassFolder {
    var cardSubtitle: String {
        let count = assignments.count
        let date = assignments.lazy.map(\.createdAt).max().map {
            $0.formatted(LibraryCardDate.style)
        } ?? "—"
        return "\(count) item\(count == 1 ? "" : "s") · \(date)"
    }
}

extension Assignment {
    var cardSubtitle: String {
        let paperCount = submissions.count
        guard paperCount > 0 else { return Format.date(createdAt) }
        return "\(paperCount) paper\(paperCount == 1 ? "" : "s") · \(Format.date(createdAt))"
    }
}

/// Resolves the first-page image for cards: blank paper first, then any
/// student page. Synchronous — `PDFProcessingService` caches page images.
enum AssignmentThumbnails {
    @MainActor
    static func firstPage(for assignment: Assignment) -> UIImage? {
        for relative in firstPageCandidates(for: assignment) {
            if let image = PDFProcessingService.shared.loadPageImage(relativePath: relative) {
                return image
            }
        }
        return nil
    }

    /// The paths a card should try, snapshotted on the main actor.
    ///
    /// The decode task must not capture `Assignment`: a SwiftData model whose
    /// context has gone (test-host teardown, a store reset, a sheet's own
    /// container) traps inside SwiftData when a relationship is read. Handing
    /// the task plain strings removes that whole failure mode. The array is
    /// also the task's id: it changes when the paper gains its first page.
    @MainActor
    static func firstPagePaths(for assignment: Assignment) -> [String] {
        firstPageCandidates(for: assignment)
    }

    /// Decoded off the main thread. A cache hit returns immediately; a miss
    /// costs one small ImageIO decode instead of a full 1600 px page.
    static func firstPage(paths: [String], maxPixelSize: CGFloat) async -> UIImage? {
        for relative in paths {
            if let image = await PDFProcessingService.shared.thumbnail(
                relativePath: relative,
                maxPixelSize: maxPixelSize
            ) {
                return image
            }
        }
        return nil
    }

    /// Blank paper first, then each student's first page in name order — the
    /// order the card has always picked from.
    @MainActor
    private static func firstPageCandidates(for assignment: Assignment) -> [String] {
        var paths: [String] = []
        if let blankRelative = assignment.blankPaperRelativePath {
            paths.append(blankRelative.replacingOccurrences(of: "blank_paper.pdf", with: "page_0.jpg"))
        }
        for submission in assignment.submissions.sorted(by: { $0.studentName < $1.studentName }) {
            if let page = submission.pages.sorted(by: { $0.pageIndex < $1.pageIndex }).first {
                paths.append(page.imageRelativePath)
            }
        }
        return paths
    }
}

/// A library card's page image, decoded at the size the glyph actually draws.
///
/// The card used to decode the full page JPEG on the main thread while the
/// shelf laid out. This asks for a thumbnail instead and shows the same ruled
/// placeholder a paper with no rendered page always showed.
private struct AssignmentPageGlyph: View {
    let assignment: Assignment
    /// Width of the front sheet in points; the height follows at 3:4.
    let width: CGFloat

    @State private var image: UIImage?

    var body: some View {
        // Read the model here, on the main actor, and hand the task only the
        // resulting paths. Keyed on the page set, not just the assignment: a
        // paper being imported gains its first page after this view exists,
        // and an id that never changes would leave the card showing its
        // placeholder until relaunch.
        let paths = AssignmentThumbnails.firstPagePaths(for: assignment)
        PaperGlyphView(image: image, width: width)
            .task(id: paths) {
                image = await AssignmentThumbnails.firstPage(
                    paths: paths,
                    // The sheet is 3:4, so its long edge is the height.
                    maxPixelSize: width * 4 / 3 * UIScreen.main.scale
                )
            }
    }
}

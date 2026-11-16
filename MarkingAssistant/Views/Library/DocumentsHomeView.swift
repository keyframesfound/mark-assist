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

    private var looseAssignments: [Assignment] {
        assignments.filter { $0.classFolder == nil }
    }

    /// The shelf: every class folder, quick-jump cards.
    /// The stream below: every assignment, newest first — the App-Store
    /// "everything one tap away" home.
    private var recentWork: [Assignment] {
        assignments.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        Group {
            if classFolders.isEmpty && assignments.isEmpty {
                EmptyStateView(
                    symbol: "doc.on.doc",
                    title: "Welcome to Mark Assist",
                    message: "Upload student work, the blank version, and the marking scheme to your Google Drive, then tap New to add work.",
                    actionTitle: "New Class Folder",
                    action: { newClassPresented = true }
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !classFolders.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionHeader("Classes", count: classFolders.count)
                                    .padding(.horizontal, 28)
                                // The shelf scrolls edge-to-edge; its inner
                                // padding aligns cards with the page margins.
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 18) {
                                        ForEach(Array(classFolders.enumerated()), id: \.element.id) { index, folder in
                                            VStack(alignment: .leading, spacing: 12) {
                                                NavigationLink {
                                                    ClassGridView(folder: folder)
                                                } label: {
                                                    FolderGlyphView(
                                                        color: Color(hex: folder.colorHex),
                                                        hasPapers: !folder.assignments.isEmpty,
                                                        height: 108
                                                    )
                                                }
                                                .buttonStyle(.pressable)
                                                .hoverLift()
                                                .accessibilityIdentifier("folderCard-\(folder.name)")

                                                // The name under the card is the
                                                // menu handle: tapping it opens
                                                // the class's actions.
                                                DocumentCaptionButton(
                                                    title: folder.name,
                                                    subtitle: folder.cardSubtitle,
                                                    actions: folderActions(folder),
                                                    accessibilityID: "folderActions-\(folder.name)"
                                                )
                                            }
                                            .frame(width: 160, alignment: .leading)
                                            .staggeredAppear(index: index)
                                        }
                                    }
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader("Recent Work", count: recentWork.count)
                                .padding(.horizontal, 28)
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 168, maximum: 184), spacing: 22)],
                                spacing: 28
                            ) {
                                ForEach(Array(recentWork.enumerated()), id: \.element.id) { index, assignment in
                                    assignmentCell(assignment)
                                        .staggeredAppear(index: index)
                                }
                            }
                            .padding(.horizontal, 28)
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
                newMenu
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

    private func assignmentCell(_ assignment: Assignment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                NavigationLink {
                    AssignmentDetailGridView(assignment: assignment)
                } label: {
                    PaperGlyphView(
                        image: AssignmentThumbnails.firstPage(for: assignment),
                        width: 144
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.pressable)
                .hoverLift()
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
        Group {
            if favorites.isEmpty {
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
                        ForEach(favorites) { assignment in
                            VStack(alignment: .leading, spacing: 12) {
                                NavigationLink {
                                    AssignmentDetailGridView(assignment: assignment)
                                } label: {
                                    PaperGlyphView(
                                        image: AssignmentThumbnails.firstPage(for: assignment),
                                        width: 144
                                    )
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

/// Caption lines under the library cards. The card artwork is its own view so
/// it can be the navigation target while the caption stays a menu button.
extension ClassFolder {
    var cardSubtitle: String {
        let count = assignments.count
        let date = assignments.map(\.createdAt).max().map {
            $0.formatted(.dateTime.day().month().year())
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
    static func firstPage(for assignment: Assignment) -> UIImage? {
        if let blankRelative = assignment.blankPaperRelativePath {
            let pagePath = blankRelative.replacingOccurrences(of: "blank_paper.pdf", with: "page_0.jpg")
            if let image = PDFProcessingService.shared.loadPageImage(relativePath: pagePath) {
                return image
            }
        }
        let sorted = assignment.submissions.sorted { $0.studentName < $1.studentName }
        for submission in sorted {
            if let page = submission.pages.sorted(by: { $0.pageIndex < $1.pageIndex }).first,
               let image = PDFProcessingService.shared.loadPageImage(relativePath: page.imageRelativePath) {
                return image
            }
        }
        return nil
    }
}

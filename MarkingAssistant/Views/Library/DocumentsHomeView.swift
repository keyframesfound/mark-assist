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
    /// Folder awaiting delete confirmation — set by long-pressing a folder.
    @State private var folderToDelete: ClassFolder?
    @State private var assignmentToDelete: Assignment?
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
                                            NavigationLink {
                                                ClassGridView(folder: folder)
                                            } label: {
                                                GNFolderCard(folder: folder)
                                            }
                                            .buttonStyle(.pressable)
                                            .hoverLift()
                                            .staggeredAppear(index: index)
                                            // Hold the folder to delete it —
                                            // the shelf is the only place a
                                            // class can be removed.
                                            .contextMenu {
                                                Button(role: .destructive) {
                                                    folderToDelete = folder
                                                } label: {
                                                    Label("Delete Class Folder…", systemImage: "trash")
                                                }
                                            }
                                            .accessibilityIdentifier("folderCard-\(folder.name)")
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
        .confirmationDialog(
            "Delete “\(assignmentToDelete?.title ?? "")”?",
            isPresented: deleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete Assignment", role: .destructive) {
                if let assignment = assignmentToDelete {
                    FileStorageManager.shared.removeAssignment(assignment.id)
                    modelContext.delete(assignment)
                    try? modelContext.save()
                    MAHaptic.fire(.warning)
                }
            }
        } message: {
            Text("The assignment, its student papers, and all marks are permanently deleted.")
        }
        .confirmationDialog(
            "Delete “\(folderToDelete?.name ?? "")”?",
            isPresented: folderDeleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let folder = folderToDelete {
                    delete(folder)
                }
            }
        } message: {
            Text("The class folder and every assignment inside it — papers, marks, and highlights — are permanently deleted. Files in Google Drive are left untouched.")
        }
    }

    private var folderDeleteDialogPresented: Binding<Bool> {
        Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )
    }

    /// Deleting a class takes its assignments with it: SwiftData cascades the
    /// records, so their paper folders on disk are removed here — nothing
    /// will ever point at them again.
    private func delete(_ folder: ClassFolder) {
        for assignment in folder.assignments {
            FileStorageManager.shared.removeAssignment(assignment.id)
        }
        modelContext.delete(folder)
        try? modelContext.save()
        MAHaptic.fire(.warning)
    }

    private var deleteDialogPresented: Binding<Bool> {
        Binding(
            get: { assignmentToDelete != nil },
            set: { if !$0 { assignmentToDelete = nil } }
        )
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
        ZStack(alignment: .topTrailing) {
            NavigationLink {
                AssignmentDetailGridView(assignment: assignment)
            } label: {
                GNAssignmentCard(assignment: assignment)
            }
            .buttonStyle(.pressable)
            .hoverLift()

            favoriteButton(assignment)
        }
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
    @State private var assignmentToDelete: Assignment?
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
                            NavigationLink {
                                AssignmentDetailGridView(assignment: assignment)
                            } label: {
                                GNAssignmentCard(assignment: assignment)
                            }
                            .buttonStyle(.pressable)
                            .contextMenu {
                                Button(role: .destructive) {
                                    assignmentToDelete = assignment
                                } label: {
                                    Label("Delete Assignment", systemImage: "trash")
                                }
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
        .confirmationDialog(
            "Delete “\(assignmentToDelete?.title ?? "")”?",
            isPresented: Binding(
                get: { assignmentToDelete != nil },
                set: { if !$0 { assignmentToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Assignment", role: .destructive) {
                if let assignment = assignmentToDelete {
                    FileStorageManager.shared.removeAssignment(assignment.id)
                    modelContext.delete(assignment)
                    try? modelContext.save()
                    MAHaptic.fire(.warning)
                }
            }
        } message: {
            Text("The assignment, its student papers, and all marks are permanently deleted.")
        }
    }
}

// MARK: - Cards

/// A Goodnotes-style colored folder card for a class.
/// A class folder on the shelf — the macOS-style two-panel folder object in
/// the class color, sheets peeking out when it holds work.
struct GNFolderCard: View {
    let folder: ClassFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FolderGlyphView(
                color: Color(hex: folder.colorHex),
                hasPapers: !folder.assignments.isEmpty,
                height: 108
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                Text("\(folder.assignments.count) item\(folder.assignments.count == 1 ? "" : "s") · \(dateText)")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .lineLimit(1)
            }
        }
        .frame(width: 160, alignment: .leading)
    }

    private var dateText: String {
        folder.assignments.map(\.createdAt).max().map {
            $0.formatted(.dateTime.day().month().year())
        } ?? "—"
    }
}

/// A Goodnotes-style assignment card: the first page as a chunky 3:4 paper
/// stack — same footprint family as the folder cards, title beneath.
struct GNAssignmentCard: View {
    let assignment: Assignment

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaperGlyphView(
                image: AssignmentThumbnails.firstPage(for: assignment),
                width: 144
            )
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(assignment.title)
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String {
        let paperCount = assignment.submissions.count
        let detail = paperCount == 0
            ? Format.date(assignment.createdAt)
            : "\(paperCount) paper\(paperCount == 1 ? "" : "s") · \(Format.date(assignment.createdAt))"
        return detail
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

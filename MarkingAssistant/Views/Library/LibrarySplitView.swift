import SwiftData
import SwiftUI

/// Top-level destinations in the library sidebar.
enum LibrarySection: Hashable {
    case documents
    case favorites
    case profiles
    case settings
}

/// A library item awaiting delete confirmation.
enum LibraryDeleteRequest: Identifiable {
    case folder(ClassFolder)
    case assignment(Assignment)
    /// A multi-selection from Select Items.
    case selection(folders: [ClassFolder], assignments: [Assignment])

    var id: String {
        switch self {
        case .folder(let folder): return "folder-\(folder.id)"
        case .assignment(let assignment): return "assignment-\(assignment.id)"
        case .selection(let folders, let assignments):
            return "selection-\(folders.count)-\(assignments.count)-\(folders.map { $0.id.uuidString }.joined())-\(assignments.map { $0.id.uuidString }.joined())"
        }
    }

    var title: String {
        switch self {
        case .folder(let folder): return "Delete “\(folder.name)”?"
        case .assignment(let assignment): return "Delete “\(assignment.title)”?"
        case .selection(let folders, let assignments):
            let count = folders.count + assignments.count
            return count == 1 ? "Delete 1 Item?" : "Delete \(count) Items?"
        }
    }

    var message: String {
        switch self {
        case .folder:
            return "The class folder and every assignment inside it — papers, marks, and highlights — are permanently deleted. Files in Google Drive are left untouched."
        case .assignment:
            return "The assignment, its student papers, and all marks are permanently deleted."
        case .selection:
            return "The selected folders and papers — with their marks and highlights — are permanently deleted. Files in Google Drive are left untouched."
        }
    }

    var confirmTitle: String {
        switch self {
        case .folder: return "Delete Class Folder"
        case .assignment: return "Delete Assignment"
        case .selection(let folders, let assignments):
            return folders.count + assignments.count == 1 ? "Delete Item" : "Delete Items"
        }
    }
}

/// Shell state shared with root screens: the sidebar toggle, and the single
/// delete confirmation — presented here so it centres over the whole window
/// instead of only the column that asked for it.
@MainActor
final class LibraryShellModel: ObservableObject {
    @Published var sidebarVisible = true
    @Published var deleteRequest: LibraryDeleteRequest?

    func requestDelete(_ request: LibraryDeleteRequest) {
        deleteRequest = request
    }
}

/// The library shell, Goodnotes-style: the menu is a **floating rounded
/// panel** set into page gutters — not a flush edge strip. Navigation rows
/// carry a full-width neutral selected pill (the icon keeps the color), the
/// collapse toggle lives at the panel's top corner, and classes sit beneath
/// with spacing instead of dividers. The detail column owns its width.
struct LibrarySplitView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var activeProfile: ActiveProfileStore
    @Query(sort: [SortDescriptor(\ClassFolder.sortOrder), SortDescriptor(\ClassFolder.createdAt)])
    private var classFolders: [ClassFolder]
    @Query(sort: [SortDescriptor(\MarkingProfile.updatedAt, order: .reverse)])
    private var markingProfiles: [MarkingProfile]

    @State private var selection: LibrarySection = .documents
    /// Bound to the detail stack for programmatic unwinds. View-based
    /// NavigationLinks don't record into this path, so section changes also
    /// rebuild the stack (via `stackToken`) to drop whatever was pushed.
    @State private var libraryPath = NavigationPath()
    @State private var stackToken = 0
    @State private var newClassPresented = false
    /// Class folder pushed from the sidebar (plain button + item push —
    /// NavigationLink can't live outside the detail NavigationStack).
    @State private var pushedFolder: ClassFolder?

    /// Held as StateObject — creating it inline in `body` would hand a fresh
    /// instance to the environment on every render and reset the toggle.
    @StateObject private var shell = LibraryShellModel()

    /// The selected pill glides between sidebar rows.
    @Namespace private var sidebarPill

    /// Scribble is a system setting the app cannot turn on for anyone. The
    /// first launch explains it once, and the live test on its last page is
    /// what actually tells the teacher whether it is on.
    @AppStorage("tutorialSeen") private var tutorialSeen = false
    @State private var showScribbleSetup = false

    var body: some View {
        HStack(spacing: 14) {
            if shell.sidebarVisible {
                sidebar
                    .padding(.leading, 8)
                    .padding(.vertical, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            detail
        }
        .background(MAColor.surface)
        // No implicit animation on the panel: the marking workspace hides it
        // programmatically when a paper opens, and animating that width would
        // rescale the pages while they are being revealed. User-initiated
        // toggles wrap themselves in `withAnimation` instead.
        .sheet(isPresented: $newClassPresented) {
            NewClassSheet()
        }
        // Full screen, not a form sheet: the pages carry figures that a
        // centred iPad sheet clips.
        .fullScreenCover(isPresented: $showScribbleSetup) {
            AppTutorialView()
        }
        .task {
            // After the launch plate, never over it — and never in a UI test,
            // where a sheet arriving on its own would eat the first tap.
            guard !tutorialSeen,
                  !ProcessInfo.processInfo.arguments.contains("-uiTesting")
            else { return }
            try? await Task.sleep(for: .milliseconds(1400))
            guard !tutorialSeen else { return }
            showScribbleSetup = true
        }
        // A native alert, not a hand-rolled card: it is queued behind the menu
        // that raised it, so it fades in cleanly instead of inheriting the
        // context menu's dismissal animation and appearing half-transparent.
        .alert(
            shell.deleteRequest?.title ?? "Delete",
            isPresented: Binding(
                get: { shell.deleteRequest != nil },
                set: { if !$0 { shell.deleteRequest = nil } }
            ),
            presenting: shell.deleteRequest
        ) { request in
            Button(request.confirmTitle, role: .destructive) {
                shell.deleteRequest = nil
                confirmDelete(request)
            }
            Button("Cancel", role: .cancel) {
                shell.deleteRequest = nil
            }
        } message: { request in
            Text(request.message)
        }
        .environmentObject(shell)
    }

    // MARK: Sidebar panel

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Panel header — just the collapse control at the top corner.
            HStack {
                Spacer()
                Button {
                    withAnimation(MASpring.resolved(.default, reduceMotion: false)) {
                        shell.sidebarVisible = false
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .frame(width: 32, height: 32)
                        .background(
                            MAColor.surfaceContainer,
                            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                        )
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Hide Sidebar")
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ForEach(sidebarRows, id: \.section) { row in
                sidebarRow(row)
            }

            // Class folders mirror into the sidebar for quick jumps, keeping
            // the Documents shelf as the primary surface. They sit directly
            // beneath the fixed nav rows in their own scroll area: a long
            // class list scrolls here while Documents/Favorites/Settings and
            // the profile switcher stay exactly where they are.
            if !classFolders.isEmpty {
                Text("Classes")
                    .font(.maLabelSM)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(MAColor.outline)
                    .padding(.top, 14)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(classFolders) { folder in
                        classRow(folder)
                    }
                }
                .padding(.bottom, 6)
            }
            // No rubber-banding when every class already fits.
            .scrollBounceBehavior(.basedOnSize)

            // The switcher pins to the panel's bottom edge; the class scroll
            // area above absorbs all leftover height.
            profileSwitcher
                .padding(.top, 16)
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
        }
        .frame(width: 260)
        .background(
            MAColor.surfaceLow,
            in: RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
                .strokeBorder(MAColor.paperSeam, lineWidth: 1)
        }
        .maElevation(.card)
    }

    private struct SidebarRow {
        let section: LibrarySection
        let title: String
        let symbol: String
    }

    private var sidebarRows: [SidebarRow] {
        [
            SidebarRow(section: .documents, title: "Documents", symbol: "folder"),
            SidebarRow(section: .favorites, title: "Favorites", symbol: "star"),
            SidebarRow(section: .settings, title: "Settings", symbol: "gearshape"),
        ]
    }

    /// Goodnotes row anatomy: plain icon + label, generous height, and a
    /// full-width **neutral** pill for the selected row — elevated white on
    /// the warm panel, with the icon carrying the color.
    private func sidebarRow(_ row: SidebarRow) -> some View {
        let isSelected = selection == row.section
        return Button {
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                selection = row.section
                // A pushed class grid would otherwise keep covering the new
                // root — pop it whenever the section changes.
                pushedFolder = nil
                // Changing `selection` alone only swaps the view *under* the
                // stack's pushed entries; emptying the path unwinds anything
                // pushed from the old root (assignment detail, class grid).
                libraryPath = NavigationPath()
                stackToken += 1
            }
            MAHaptic.fire(.light)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: row.symbol)
                    .font(.system(size: 17, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? MAColor.primary : MAColor.onSurfaceVariant)
                    .frame(width: 24)
                Text(row.title)
                    .font(isSelected ? .maLabelMD : .maBodyMD)
                    .foregroundStyle(isSelected ? MAColor.onSurface : MAColor.onSurfaceVariant)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background {
                // One shared elevated pill that glides between rows.
                if isSelected {
                    RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                        .fill(MAColor.surfaceLowest)
                        .shadow(color: .black.opacity(0.05), radius: 3, x: 0, y: 1)
                        .matchedGeometryEffect(id: "sidebar-selection", in: sidebarPill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityIdentifier("sidebar-\(row.title)")
    }

    /// Quick class jump: a miniature of the real folder shape in the class
    /// color, name, and paper count.
    private func classRow(_ folder: ClassFolder) -> some View {
        Button {
            // Unwind whatever the current root pushed (e.g. an open
            // assignment detail) so the class grid lands on a clean stack
            // instead of stacking on top of it.
            libraryPath = NavigationPath()
            pushedFolder = folder
        } label: {
            HStack(spacing: 10) {
                MiniFolderGlyph(color: Color(hex: folder.colorHex))
                Text(folder.name)
                    .font(.maBodyMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(folder.assignments.count)")
                    .font(.maCaption.monospacedDigit())
                    .foregroundStyle(MAColor.outline)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        // Sidebar rows are compact — the shelf cards use their caption as the
        // menu handle, but a row has no caption, so it keeps the hold gesture.
        .contextMenu {
            Button(role: .destructive) {
                shell.deleteRequest = .folder(folder)
            } label: {
                Label("Delete Class Folder", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("sidebarClass-\(folder.name)")
    }

    /// Deletes the confirmed item: on-disk papers go first, then SwiftData
    /// cascades the records (a class takes its assignments with it).
    ///
    /// The delete waits one moment. An open assignment screen reads the
    /// model in its own `body`; deleting it out from under that view is a
    /// SwiftData assertion, not a graceful pop. The screen is told to leave
    /// first, then the records go.
    private func confirmDelete(_ request: LibraryDeleteRequest) {
        var foldersToDelete: [ClassFolder] = []
        var assignmentsToDelete: [Assignment] = []

        switch request {
        case .folder(let folder):
            foldersToDelete = [folder]
            assignmentsToDelete = folder.assignments
        case .assignment(let assignment):
            assignmentsToDelete = [assignment]
        case .selection(let folders, let assignments):
            foldersToDelete = folders
            let folderAssignmentIDs = Set(folders.flatMap { $0.assignments.map(\.id) })
            // An assignment inside a deleted class is already gone with it.
            assignmentsToDelete = assignments.filter {
                !folderAssignmentIDs.contains($0.id)
            }
        }

        for assignment in assignmentsToDelete {
            NotificationCenter.default.post(
                name: .assignmentWillBeDeleted,
                object: assignment.id
            )
        }

        // A class folder screen reads its assignments too, so it also leaves
        // before the records go.
        if let open = pushedFolder,
           foldersToDelete.contains(where: { $0.id == open.id }) {
            libraryPath = NavigationPath()
            pushedFolder = nil
        }

        let doomedFolders = foldersToDelete
        let doomedAssignments = assignmentsToDelete
        let context = modelContext

        Task { @MainActor in
            // One run-loop turn is enough for the screens to start leaving;
            // the short wait clears the pop animation as well.
            try? await Task.sleep(nanoseconds: 450_000_000)
            for assignment in doomedAssignments {
                FileStorageManager.shared.removeAssignment(assignment.id)
                context.delete(assignment)
            }
            for folder in doomedFolders {
                context.delete(folder)
            }
            try? context.save()
            MAHaptic.fire(.warning)
        }
    }

    // MARK: Profile switcher

    /// The profile the picker should show: the stored choice when it still
    /// exists, otherwise the most recently updated profile — so the switcher
    /// (and the Add Work wizard) always names something sensible.
    private var resolvedActiveProfile: MarkingProfile? {
        if
            let id = activeProfile.activeProfileID,
            let match = markingProfiles.first(where: { $0.id == id })
        {
            return match
        }
        return markingProfiles.first
    }

    /// Bottom-of-panel profile switcher — a single row (icon + name + up/down
    /// chevrons) that opens a menu of marking profiles. Chooser + shortcut to
    /// the full editor in one place, replacing the old sidebar nav row.
    ///
    /// The profiles are flat rows, not a nested `Picker` submenu: on iPad a
    /// nested picker closes the whole menu as soon as its row is tapped, which
    /// read as "the dropdown shuts when I click the arrow".
    private var profileSwitcher: some View {
        Menu {
            if markingProfiles.isEmpty {
                Text("No profiles yet")
            } else {
                ForEach(markingProfiles) { profile in
                    Button {
                        activeProfile.activeProfileID = profile.id
                    } label: {
                        if resolvedActiveProfile?.id == profile.id {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
                if resolvedActiveProfile != nil {
                    Divider()
                    Button("No Profile") {
                        activeProfile.activeProfileID = nil
                    }
                }
            }
            Divider()
            Button {
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    selection = .profiles
                    pushedFolder = nil
                    libraryPath = NavigationPath()
                    stackToken += 1
                }
            } label: {
                Label("Manage Profiles", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checklist")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MAColor.primary)
                    .frame(width: 30, height: 30)
                    .background(
                        MAColor.secondaryContainer,
                        in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                    )
                Text(resolvedActiveProfile?.name ?? "No Marking Profile")
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MAColor.outline)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(
                MAColor.surfaceLowest,
                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    .strokeBorder(MAColor.paperSeam, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.05), radius: 3, x: 0, y: 1)
            .contentShape(RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
        }
        .accessibilityIdentifier("sidebarProfilePicker")
        .accessibilityLabel("Marking Profile: \(resolvedActiveProfile?.name ?? "None")")
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        NavigationStack(path: $libraryPath) {
            Group {
                switch selection {
                case .documents:
                    DocumentsHomeView(newClassPresented: $newClassPresented)
                case .favorites:
                    FavoritesView(newClassPresented: $newClassPresented)
                case .profiles:
                    ProfileListView()
                case .settings:
                    SettingsView()
                }
            }
            .navigationDestination(item: $pushedFolder) { folder in
                ClassGridView(folder: folder)
            }
        }
        .id("\(stackToken)-\(selection)")
    }
}

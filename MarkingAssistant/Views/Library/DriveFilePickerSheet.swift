import SwiftUI

/// Browser and search for Google Drive PDF files — the "choose the marking
/// scheme / blank version" counterpart of `DriveFolderPickerSheet`.
///
/// The scheme and the blank paper are usually filed in different folders, and
/// often not in the class's work folder. So browsing opens on the real path to
/// the start folder and can be walked all the way up to My Drive and back down
/// into any other folder, and typing in the search field covers all of Drive.
struct DriveFilePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// The folder browsing opens in. Its whole path is resolved, so the
    /// teacher can walk out of it. Search ignores it.
    var startFolderID: String = "root"

    /// (driveFileID, fileName) the user chose.
    let onPick: (String, String) -> Void

    @State private var path: [GoogleDriveService.DriveFolderPath] = []
    @State private var entries: [GoogleDriveService.DriveFile] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSigningIn = false
    @ObservedObject private var auth = AuthService.shared

    private var currentFolderID: String {
        path.last?.id ?? startFolderID
    }

    var body: some View {
        NavigationStack {
            Group {
                if !auth.isDriveAvailable {
                    EmptyStateView(
                        symbol: "icloud.slash",
                        title: "Google Not Configured",
                        message: "Add GoogleService-Info.plist to enable Google Drive."
                    )
                } else if !auth.isSignedIn {
                    DriveSignInCard(isLoading: isSigningIn, action: { signIn() })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(MAColor.surface)
                } else {
                    fileList
                }
            }
            .navigationTitle("Choose PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .searchable(text: $searchText, prompt: "Search PDFs")
            .onChange(of: searchText) { _, newValue in
                Task { await load(query: newValue) }
            }
            .task {
                await begin()
            }
            .safeAreaInset(edge: .bottom) {
                // A Drive-wide result has no place in the breadcrumb.
                if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    breadcrumbBar
                }
            }
            .drivePrompt(
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                ),
                message: errorMessage ?? "",
                primaryTitle: auth.isSignedIn ? "Try Again" : "Sign in to Google",
                primaryImage: auth.isSignedIn ? "arrow.clockwise" : "person.crop.circle.badge.checkmark",
                isPrimaryLoading: isSigningIn,
                onPrimary: { resolvePrompt() }
            )
        }
        .presentationDetents([.large])
    }

    private var fileList: some View {
        List {
            Section {
                if isLoading {
                    // Same silhouette as the rows that replace it, so the list
                    // keeps its height instead of jumping when files arrive.
                    RuledPageSkeleton(rows: 5, label: "Loading files")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .loadingGate()
                } else if entries.isEmpty {
                    ContentUnavailableView(
                        isSearching ? "No PDFs match" : "No PDFs here",
                        systemImage: "doc.richtext",
                        description: Text(
                            isSearching
                                ? "Try a different name — the search covers all of your Drive."
                                : "Open a folder, or search all of Drive for the scheme or blank version."
                        )
                    )
                } else {
                    ForEach(entries, id: \.id) { file in
                        let isFolder = file.mimeType == "application/vnd.google-apps.folder"
                        Button {
                            if isFolder {
                                path.append(
                                    GoogleDriveService.DriveFolderPath(id: file.id, name: file.name)
                                )
                                Task { await load(query: nil) }
                            } else {
                                onPick(file.id, file.name)
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isFolder ? "folder.fill" : "doc.richtext.fill")
                                    .font(.title3)
                                    .foregroundStyle(isFolder ? MAColor.primary : MAColor.tertiaryContainer.opacity(0.85))
                                Text(file.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if isFolder {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(MAColor.outline)
                                } else {
                                    Image(systemName: "checkmark.circle")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(MAColor.primary)
                                }
                            }
                        }
                    }
                }
            } footer: {
                Text(
                    isSearching
                        ? "Results from all of your Drive."
                        : "Browse anywhere in Drive, or tap a PDF to choose it."
                )
            }
        }
    }

    /// The real path to the folder on screen: My Drive first, the open folder
    /// last. Tapping a crumb walks back to it, and the leading chevron climbs
    /// one level — that is how a scheme filed in one folder and a blank paper
    /// filed in another are both reachable without searching by name.
    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if path.count > 1 {
                    Button {
                        goUp()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MAColor.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(MAColor.secondaryContainer.opacity(0.7), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Up one folder")
                }

                ForEach(Array(path.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MAColor.outline)
                    }
                    Button {
                        path = Array(path.prefix(index + 1))
                        Task { await load(query: nil) }
                    } label: {
                        Text(crumb.name)
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(index == path.count - 1 ? MAColor.onPrimary : MAColor.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                index == path.count - 1 ? MAColor.primary : MAColor.secondaryContainer.opacity(0.7),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, 14)
        }
        .defaultScrollAnchor(.trailing)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    /// Resolves where the start folder sits, then lists it. If the walk fails
    /// (offline, or a folder deleted on Drive), fall back to My Drive rather
    /// than showing an empty screen with no way out.
    private func begin() async {
        do {
            path = try await GoogleDriveService.shared.folderPath(to: startFolderID)
        } catch {
            path = [GoogleDriveService.DriveFolderPath(id: "root", name: "My Drive")]
        }
        await load(query: nil)
    }

    private func goUp() {
        guard path.count > 1 else { return }
        path.removeLast()
        Task { await load(query: nil) }
    }

    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
                // The path walk needed a token, so it failed before sign-in.
                await begin()
                errorMessage = nil
            } catch {
                if !AuthService.isUserCancellation(error) {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func resolvePrompt() {
        if !auth.isSignedIn {
            signIn()
        } else {
            Task { await begin() }
        }
    }

    private func load(query: String?) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let trimmed = (query ?? "").trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                // The search is Drive-wide on purpose: the scheme and blank
                // paper are often filed somewhere other than the work folder.
                entries = try await GoogleDriveService.shared.searchPDFs(named: trimmed)
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            } else {
                let children = try await GoogleDriveService.shared.listChildren(of: currentFolderID)
                // Folders first (navigable), then PDFs, each alphabetical.
                entries = children
                    .filter { $0.mimeType == "application/vnd.google-apps.folder" || $0.mimeType == "application/pdf" }
                    .sorted {
                        if ($0.mimeType == "application/vnd.google-apps.folder") != ($1.mimeType == "application/vnd.google-apps.folder") {
                            return $0.mimeType == "application/vnd.google-apps.folder"
                        }
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            entries = []
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

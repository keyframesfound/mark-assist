import SwiftUI

/// Breadcrumb browser for Google Drive PDF files — the "choose the marking
/// scheme / blank version" counterpart of `DriveFolderPickerSheet`. Starts in
/// a given folder and returns the picked file's Drive ID.
struct DriveFilePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// Folder the browsing starts in (the picked work folder, usually).
    var startFolderID: String = "root"

    /// (driveFileID, fileName) the user chose.
    let onPick: (String, String) -> Void

    @State private var breadcrumb: [(id: String, name: String)] = []
    @State private var entries: [GoogleDriveService.DriveFile] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSigningIn = false
    @ObservedObject private var auth = AuthService.shared

    private var currentFolderID: String {
        breadcrumb.last?.id ?? startFolderID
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
                await load(query: nil)
            }
            .safeAreaInset(edge: .bottom) {
                breadcrumbBar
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
                        "No PDFs here",
                        systemImage: "doc.richtext",
                        description: Text("Upload the marking scheme or blank version to this folder first.")
                    )
                } else {
                    ForEach(entries, id: \.id) { file in
                        let isFolder = file.mimeType == "application/vnd.google-apps.folder"
                        Button {
                            if isFolder {
                                breadcrumb.append((file.id, file.name))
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
                Text("Subfolders are browsable; tap a PDF to choose it.")
            }
        }
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    breadcrumb = []
                    Task { await load(query: nil) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "house.fill")
                            .font(.caption2)
                        Text("Start")
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(breadcrumb.isEmpty ? MAColor.onPrimary : MAColor.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(breadcrumb.isEmpty ? MAColor.primary : MAColor.secondaryContainer.opacity(0.7), in: Capsule())
                }
                .buttonStyle(.pressable)

                ForEach(Array(breadcrumb.enumerated()), id: \.offset) { index, crumb in
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MAColor.outline)
                    Button {
                        breadcrumb = Array(breadcrumb.prefix(index + 1))
                        Task { await load(query: nil) }
                    } label: {
                        Text(crumb.name)
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(index == breadcrumb.count - 1 ? MAColor.onPrimary : MAColor.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                index == breadcrumb.count - 1 ? MAColor.primary : MAColor.secondaryContainer.opacity(0.7),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
                await load(query: searchText.isEmpty ? nil : searchText)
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
            Task { await load(query: searchText.isEmpty ? nil : searchText) }
        }
    }

    private func load(query: String?) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let children = try await GoogleDriveService.shared.listChildren(
                of: currentFolderID,
                query: query?.isEmpty == true ? nil : query
            )
            // Folders first (navigable), then PDFs, each alphabetical.
            entries = children
                .filter { $0.mimeType == "application/vnd.google-apps.folder" || $0.mimeType == "application/pdf" }
                .sorted {
                    if ($0.mimeType == "application/vnd.google-apps.folder") != ($1.mimeType == "application/vnd.google-apps.folder") {
                        return $0.mimeType == "application/vnd.google-apps.folder"
                    }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            entries = []
        }
    }
}

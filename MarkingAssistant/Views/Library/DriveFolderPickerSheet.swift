import SwiftUI

/// Native breadcrumb browser for Google Drive folders (plan §5.1).
struct DriveFolderPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// (driveFolderID, folderName) the user chose.
    let onPick: (String, String) -> Void

    enum Mode {
        case myDrive
        case sharedWithMe
    }

    @State private var mode: Mode = .myDrive
    @State private var breadcrumb: [(id: String, name: String)] = []
    @State private var folders: [GoogleDriveService.DriveFile] = []
    @State private var pdfs: [GoogleDriveService.DriveFile] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var isSigningIn = false
    @ObservedObject private var auth = AuthService.shared

    private var currentFolderID: String {
        breadcrumb.last?.id ?? "root"
    }

    /// Inside a folder the button commits that folder; at the Drive root it
    /// commits My Drive itself.
    private var confirmLabel: String {
        if breadcrumb.last != nil { return "Use This Folder" }
        return mode == .myDrive ? "Use My Drive" : "Choose Folder"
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
                    folderList
                }
            }
            .navigationTitle("Choose Drive Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(confirmLabel) {
                        if let current = breadcrumb.last {
                            onPick(current.id, current.name)
                        } else if mode == .myDrive {
                            onPick("root", "My Drive")
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(mode == .sharedWithMe && breadcrumb.isEmpty)
                    .accessibilityIdentifier("useThisFolder")
                }
            }
            .searchable(text: $searchText, prompt: "Search folders")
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

    private var folderList: some View {
        List {
            Section {
                Picker("", selection: $mode) {
                    Text("My Drive").tag(Mode.myDrive)
                    Text("Shared with Me").tag(Mode.sharedWithMe)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .onChange(of: mode) { _, _ in
                    breadcrumb = []
                    Task { await load(query: nil) }
                }
            }

            Section {
                if isLoading {
                    // Same silhouette as the rows that replace it, so the list
                    // keeps its height instead of jumping when folders arrive.
                    RuledPageSkeleton(rows: 5, label: "Loading folders")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .loadingGate()
                } else if folders.isEmpty && pdfs.isEmpty {
                    ContentUnavailableView(
                        "Nothing here",
                        systemImage: "folder",
                        description: Text(mode == .myDrive
                            ? "This folder has no subfolders or PDFs."
                            : "Shared folders will appear here.")
                    )
                } else {
                    ForEach(folders, id: \.id) { folder in
                        Button {
                            breadcrumb.append((folder.id, folder.name))
                            Task { await load(query: nil) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                    .font(.title3)
                                    .foregroundStyle(MAColor.primary)
                                Text(folder.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MAColor.outline)
                            }
                        }
                    }
                }
            } footer: {
                Text(mode == .myDrive
                    ? "Pick the folder that contains one PDF per student, e.g. “Chan Tai Man.pdf”."
                    : "Open a shared folder to choose it.")
            }

            if !pdfs.isEmpty {
                Section {
                    ForEach(pdfs, id: \.id) { pdf in
                        HStack(spacing: 12) {
                            Image(systemName: "doc.richtext.fill")
                                .font(.title3)
                                .foregroundStyle(MAColor.tertiaryContainer.opacity(0.85))
                            Text(pdf.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Text("PDF")
                                .font(.maCaption)
                                .foregroundStyle(MAColor.outline)
                        }
                    }
                } header: {
                    Text("PDFs in this folder")
                } footer: {
                    Text("\(pdfs.count) PDF\(pdfs.count == 1 ? "" : "s") will be imported as student work.")
                }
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
                        Text(mode == .myDrive ? "My Drive" : "Shared")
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
            if mode == .sharedWithMe && breadcrumb.isEmpty {
                folders = try await sharedFolders(query: query)
                pdfs = []
            } else {
                let children = try await GoogleDriveService.shared.listChildren(
                    of: currentFolderID,
                    query: query?.isEmpty == true ? nil : query
                )
                folders = children
                    .filter { $0.mimeType == "application/vnd.google-apps.folder" }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                pdfs = breadcrumb.isEmpty ? [] : children
                    .filter { $0.mimeType == "application/pdf" }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            folders = []
            pdfs = []
        }
    }

    /// "Shared with me" listing has no parent query; list folders from
    /// sharedWithMe scope instead.
    private func sharedFolders(query: String?) async throws -> [GoogleDriveService.DriveFile] {
        let token = try await AuthService.shared.accessToken()
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        var clauses = ["mimeType = 'application/vnd.google-apps.folder'", "trashed = false", "sharedWithMe = true"]
        if let query, !query.isEmpty {
            clauses.append("name contains '\(query)'")
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: clauses.joined(separator: " and ")),
            URLQueryItem(name: "fields", value: "files(id, name, mimeType, md5Checksum, modifiedTime)"),
            URLQueryItem(name: "pageSize", value: "50"),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw GoogleDriveService.DriveError.api(status: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return try JSONDecoder().decode(GoogleDriveService.FileListResponse.self, from: data).files
    }
}

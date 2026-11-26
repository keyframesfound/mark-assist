import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// List of marking profiles, shown in the detail column. Goodnotes-style rows:
/// icon tile, name, and usage detail with a chevron.
struct ProfileListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\MarkingProfile.updatedAt, order: .reverse)])
    private var profiles: [MarkingProfile]

    var body: some View {
        Group {
            if profiles.isEmpty {
                EmptyStateView(
                    symbol: "checklist",
                    title: "No Marking Profiles",
                    message: "A profile is a reusable Markdown instruction set: tone, rubric emphasis, and feedback language for the AI marker.",
                    actionTitle: "New Profile",
                    action: createProfile
                )
            } else {
                List {
                    ForEach(profiles) { profile in
                        NavigationLink {
                            MarkingProfileEditorView(profile: profile)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                                        .fill(MAColor.secondaryContainer)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: "checklist")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(MAColor.primary)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.name)
                                        .font(.maLabelMD)
                                        .foregroundStyle(MAColor.onSurface)
                                        .lineLimit(1)
                                    Text("\(profile.assignments.count) assignment\(profile.assignments.count == 1 ? "" : "s") · \(profile.feedbackLanguage.title)")
                                        .font(.maCaption)
                                        .foregroundStyle(MAColor.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MAColor.outline)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete { indexSet in
                        for index in indexSet {
                            modelContext.delete(profiles[index])
                        }
                        try? modelContext.save()
                        MAHaptic.fire(.warning)
                    }
                }
            }
        }
        .navigationTitle("Marking Profiles")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { SidebarRevealButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    createProfile()
                } label: {
                    Label("New Profile", systemImage: "plus")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(MAColor.primary, in: Capsule())
                        .shadow(color: MAColor.primary.opacity(0.2), radius: 6, x: 0, y: 2)
                }
                .accessibilityIdentifier("newProfile")
            }
        }
    }

    private func createProfile() {
        let profile = MarkingProfile(name: "New Profile")
        modelContext.insert(profile)
        try? modelContext.save()
        MAHaptic.fire(.light)
    }
}

/// Markdown editor with a live preview and feedback-language picker.
struct MarkingProfileEditorView: View {
    @Bindable var profile: MarkingProfile

    @Environment(\.modelContext) private var modelContext

    @State private var showPreview = false
    @State private var isImportingReferences = false
    @State private var isAnalysingReferences = false
    @State private var analysisError: String?
    @State private var showGuidance = true

    var body: some View {
        Form {
            Section {
                TextField("Profile Name", text: $profile.name)
            } header: {
                Text("Name")
            }

            Section {
                Picker("Feedback Language", selection: $profile.feedbackLanguage) {
                    ForEach(FeedbackLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
            } header: {
                Text("Feedback")
            } footer: {
                Text("Match Student's Language replies in the language the student used.")
            }

            Section {
                TextEditor(text: $profile.contentMarkdown)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 240)
            } header: {
                Text("Instructions (Markdown)")
            } footer: {
                Text("Describe how strict to mark, what counts as a working mark, and anything the AI should watch for.")
            }

            Section {
                ForEach(profile.referenceFiles) { file in
                    HStack(spacing: 12) {
                        Image(systemName: "doc.richtext.fill")
                            .font(.title3)
                            .foregroundStyle(MAColor.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .font(.maLabelMD)
                                .foregroundStyle(MAColor.onSurface)
                                .lineLimit(1)
                            Text(referenceDetail(for: file))
                                .font(.maCaption)
                                .foregroundStyle(MAColor.onSurfaceVariant)
                        }
                        Spacer()
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            removeReference(file)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }

                Button {
                    isImportingReferences = true
                } label: {
                    Label("Add PDFs", systemImage: "doc.badge.plus")
                }

                Button {
                    analyseReferences()
                } label: {
                    HStack(spacing: 8) {
                        if isAnalysingReferences {
                            InkSettleDots(color: MAColor.primary, size: 5)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isAnalysingReferences ? "Analysing…" : "Analyse & Build Reference")
                    }
                }
                .disabled(profile.referenceFiles.isEmpty || isAnalysingReferences)

                if let analysisError {
                    Text(analysisError)
                        .font(.maCaption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Reference Marking Schemes")
            } footer: {
                Text("Upload previous years' marking schemes (e.g. HKDSE). Analyse distils them into a reference guide the AI marker follows beside your instructions — the rubric always wins.")
            }

            if !profile.referenceGuidance.isEmpty {
                Section {
                    if showGuidance {
                        Text(profile.referenceGuidance)
                            .font(.maBodySM)
                            .foregroundStyle(MAColor.onSurface)
                    }
                    Button {
                        withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                            showGuidance.toggle()
                        }
                    } label: {
                        Label(
                            showGuidance ? "Hide Reference Guide" : "Show Reference Guide",
                            systemImage: showGuidance ? "chevron.up" : "chevron.down"
                        )
                    }
                    Button(role: .destructive) {
                        profile.referenceGuidance = ""
                        profile.referenceGuidanceUpdatedAt = nil
                        try? modelContext.save()
                    } label: {
                        Label("Clear Reference Guide", systemImage: "trash")
                    }
                } header: {
                    Text("Generated Reference Guide")
                } footer: {
                    if let date = profile.referenceGuidanceUpdatedAt {
                        Text("Built \(date.formatted(date: .abbreviated, time: .shortened)) · saved beside the PDFs as reference.md")
                    }
                }
            }

            if showPreview {
                Section("Preview") {
                    if let attributed = try? AttributedString(
                        markdown: profile.contentMarkdown,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    ) {
                        Text(attributed)
                    } else if profile.contentMarkdown.isEmpty {
                        Text("Nothing to preview yet.")
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(profile.contentMarkdown)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                        showPreview.toggle()
                    }
                } label: {
                    Label(
                        showPreview ? "Hide Preview" : "Preview",
                        systemImage: showPreview ? "doc.text" : "eye"
                    )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(showPreview ? MAColor.primary : .primary)
                }
                .accessibilityLabel(showPreview ? "Hide Preview" : "Show Preview")
            }
        }
        .onChange(of: profile.contentMarkdown) { _, _ in
            profile.updatedAt = Date()
        }
        .fileImporter(
            isPresented: $isImportingReferences,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: true
        ) { result in
            handleReferenceImport(result)
        }
        .onDisappear {
            try? modelContext.save()
        }
    }

    // MARK: Reference schemes

    private func handleReferenceImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            analysisError = error.localizedDescription
        case .success(let urls):
            var files = profile.referenceFiles
            for url in urls {
                if let file = try? ProfileReferenceService.importPDF(from: url, profile: profile) {
                    files.append(file)
                }
            }
            profile.referenceFiles = files
            profile.updatedAt = Date()
            try? modelContext.save()
            MAHaptic.fire(.light)
        }
    }

    private func removeReference(_ file: ProfileReferenceFile) {
        var files = profile.referenceFiles
        files.removeAll { $0.id == file.id }
        profile.referenceFiles = files
        ProfileReferenceService.remove(file)
        try? modelContext.save()
        MAHaptic.fire(.warning)
    }

    @MainActor
    private func analyseReferences() {
        guard !isAnalysingReferences, !profile.referenceFiles.isEmpty else { return }
        isAnalysingReferences = true
        analysisError = nil
        let profileID = profile.id
        let files = profile.referenceFiles
        Task {
            defer { isAnalysingReferences = false }
            do {
                let guidance = try await Task.detached(priority: .userInitiated) {
                    try await ProfileReferenceService.analyse(profileID: profileID, files: files)
                }.value
                profile.referenceGuidance = guidance
                profile.referenceGuidanceUpdatedAt = Date()
                profile.updatedAt = Date()
                try? modelContext.save()
                showGuidance = true
                MAHaptic.fire(.success)
            } catch {
                analysisError = error.localizedDescription
                MAHaptic.fire(.warning)
            }
        }
    }

    private func referenceDetail(for file: ProfileReferenceFile) -> String {
        let url = FileStorageManager.shared.resolve(file.relativePath)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        } ?? "PDF"
        return "\(size) · added \(file.addedAt.formatted(date: .abbreviated, time: .omitted))"
    }
}

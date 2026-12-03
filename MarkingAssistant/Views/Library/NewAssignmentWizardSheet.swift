import SwiftData
import SwiftUI

/// The teacher's flow: ① link the Drive folder holding student work, ② pick
/// the marking scheme + blank version from Drive, ③ details. On create the
/// sheet dismisses immediately and `AssignmentImportPipeline` downloads,
/// rasterises, OCRs, extracts the rubric, and starts marking in the background.
struct NewAssignmentWizardSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let folder: ClassFolder

    enum Step: Int, CaseIterable {
        case workFolder
        case schemeAndBlank
        case details
    }

    @State private var step: Step = .workFolder

    // Drive picks
    @State private var workFolderID: String?
    @State private var workFolderName: String?
    @State private var workFolderPDFCount: Int?
    @State private var checkingFolder = false
    @State private var schemeFileID: String?
    @State private var schemeFileName: String?
    @State private var blankFileID: String?
    @State private var blankFileName: String?
    /// The masters' own folder, and where marked papers are written. Both are
    /// independent of the student-work folder above.
    @State private var pickingWorkFolder = false
    @State private var pickingScheme = false
    @State private var pickingBlank = false

    // Details
    @State private var title = ""
    /// Zero until the AI has read the scheme. The paper's full score is the
    /// sum of its questions, and the extractor is the only thing that knows
    /// them, so the teacher is no longer asked for a number before import.
    /// It stays editable in the rubric pane of the marking setup screen.
    @State private var maxTotal: Double = 0
    @State private var markingMode: MarkingMode = .perStudent
    @State private var selectedProfileID: UUID?
    /// The language the paper is printed in. Drives OCR scripts, how a
    /// multiple-choice letter is read, and the feedback default — the pipeline
    /// no longer has to guess from the first page it reads.
    @State private var paperLanguage: PaperLanguage = .english
    /// nil means "follow the marking profile", the behaviour every existing
    /// paper had before this picker existed.
    @State private var feedbackLanguageOverride: FeedbackLanguage?
    /// True once the teacher has changed the feedback picker themselves. The
    /// paper-language picker fills that picker in for a Chinese paper, and a
    /// later switch back to English must clear its own default without
    /// erasing a choice the teacher actually made — including "use profile".
    @State private var feedbackLanguageChosenByTeacher = false
    @Query private var profiles: [MarkingProfile]
    @EnvironmentObject private var activeProfile: ActiveProfileStore

    @State private var signingIn = false
    @State private var signInError: String?
    @ObservedObject private var auth = AuthService.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stepNavigator
                Divider().overlay(MAColor.paperSeam)
                Group {
                    switch step {
                    case .workFolder: workFolderStep.transition(stepTransition)
                    case .schemeAndBlank: schemeAndBlankStep.transition(stepTransition)
                    case .details: detailsStep.transition(stepTransition)
                    }
                }
                .animation(MASpring.resolved(.default, reduceMotion: false), value: step)
            }
            .background(MAColor.surface)
            .sheet(isPresented: $pickingWorkFolder) {
                DriveFolderPickerSheet { folderID, folderName in
                    workFolderID = folderID
                    workFolderName = folderName
                    if title.isEmpty {
                        title = folderName == "My Drive" ? "" : folderName
                    }
                    Task { await countPDFs() }
                }
            }
            .sheet(isPresented: $pickingScheme) {
                // Search covers all of Drive: the scheme is often filed
                // outside the class's work folder.
                DriveFilePickerSheet(startFolderID: workFolderID ?? "root") { fileID, fileName in
                    schemeFileID = fileID
                    schemeFileName = fileName
                }
            }
            .sheet(isPresented: $pickingBlank) {
                DriveFilePickerSheet(startFolderID: workFolderID ?? "root") { fileID, fileName in
                    blankFileID = fileID
                    blankFileName = fileName
                }
            }
        }
        .presentationDetents([.large])
        .drivePrompt(
            isPresented: Binding(
                get: { signInError != nil },
                set: { if !$0 { signInError = nil } }
            ),
            message: signInError ?? "",
            primaryTitle: "Sign in to Google",
            isPrimaryLoading: signingIn,
            onPrimary: {
                signInError = nil
                signIn()
            }
        )
        .onAppear {
            // New work starts on the sidebar's active marking profile — the
            // teacher can still swap it in the Details step.
            if selectedProfileID == nil {
                if
                    let id = activeProfile.activeProfileID,
                    profiles.contains(where: { $0.id == id })
                {
                    selectedProfileID = id
                } else {
                    selectedProfileID = profiles.first?.id
                }
            }
        }
    }

    private var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    private var nextLabel: String {
        step == .details ? "Create" : "Next"
    }

    private var canAdvance: Bool {
        switch step {
        case .workFolder:
            return workFolderID != nil && !checkingFolder
        case .schemeAndBlank:
            return schemeFileID != nil && blankFileID != nil
        case .details:
            return !title.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func advance() {
        let next: Step? = switch step {
        case .workFolder: .schemeAndBlank
        case .schemeAndBlank: .details
        case .details: nil
        }
        if let next {
            withAnimation(MASpring.resolved(.default, reduceMotion: false)) { step = next }
        } else {
            create()
        }
    }

    // MARK: Step navigator

    /// The guidelines' import-header card: Cancel / centered title + step /
    /// primary Next, with a progress bar filling as the teacher advances.
    private var stepNavigator: some View {
        VStack(spacing: 14) {
            HStack {
                // Back chevron once past step one, then Cancel — both ghost.
                HStack(spacing: 8) {
                    if step != .workFolder {
                        Button {
                            withAnimation(MASpring.resolved(.default, reduceMotion: false)) {
                                step = Step(rawValue: step.rawValue - 1) ?? .workFolder
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MAColor.primary)
                                .frame(width: 30, height: 30)
                                .background(MAColor.surfaceContainer, in: Circle())
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Back")
                    }
                    Button("Cancel") { dismiss() }
                        .font(.maBodyMD)
                        .foregroundStyle(MAColor.primary)
                        .buttonStyle(.plain)
                }
                .frame(width: 150, alignment: .leading)

                Spacer()

                VStack(spacing: 2) {
                    Text("Add Work")
                        .font(.maHeadlineSM)
                        .foregroundStyle(MAColor.onSurface)
                    Text("Step \(step.rawValue + 1) of 3 • \(stepName(step))")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }

                Spacer()

                Button {
                    advance()
                } label: {
                    Text(nextLabel)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onPrimary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(
                            canAdvance ? MAColor.primary : MAColor.outline.opacity(0.35),
                            in: Capsule()
                        )
                }
                .buttonStyle(.pressable)
                .disabled(!canAdvance)
                .frame(width: 150, alignment: .trailing)
                .accessibilityIdentifier("wizardNext")
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(MAColor.surfaceContainer)
                    Capsule()
                        .fill(MAColor.primary)
                        .frame(width: geo.size.width * progressFraction)
                }
            }
            .frame(height: 6)
            .animation(MASpring.resolved(.default, reduceMotion: false), value: step)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(MAColor.surfaceLowest)
    }

    private var progressFraction: Double {
        Double(step.rawValue + 1) / Double(Step.allCases.count)
    }

    private func stepName(_ step: Step) -> String {
        switch step {
        case .workFolder: "Student Work"
        case .schemeAndBlank: "Scheme & Blank"
        case .details: "Details"
        }
    }

    // MARK: Step 1 — work folder

    private var workFolderStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !auth.isDriveAvailable || !auth.isSignedIn {
                    signInCard
                } else {
                    folderPickCard
                    if checkingFolder {
                        AIThinkingRow(message: "Looking inside the folder…")
                            .padding(.vertical, 6)
                    } else if let count = workFolderPDFCount, workFolderID != nil {
                        Label(
                            count == 0
                                ? "No PDFs in this folder yet — upload student work to Drive."
                                : "\(count) PDF\(count == 1 ? "" : "s") found in this folder.",
                            systemImage: count == 0 ? "exclamationmark.triangle" : "checkmark.circle.fill"
                        )
                        .font(.maBodyMD)
                        .foregroundStyle(count == 0 ? MAColor.onTertiaryFixedVariant : MAColor.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(MAColor.surfaceLowest)
                        .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
                    }
                }
            }
            .padding(20)
        }
    }

    private var signInCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(MAColor.primary.opacity(0.12))
                    .frame(width: 76, height: 76)
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 34))
                    .foregroundStyle(MAColor.primary)
            }
            Text("Sign in to Google Drive")
                .font(.maHeadlineSM)
                .foregroundStyle(MAColor.onSurface)
            Text("Link your school Google account to import student work, the marking scheme, and the blank version.")
                .font(.maBodyMD)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .multilineTextAlignment(.center)
            Button {
                signIn()
            } label: {
                Label(signingIn ? "Signing In…" : "Sign In", systemImage: "person.crop.circle")
                    .font(.maLabelMD)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(MAColor.primary)
            .disabled(signingIn)
            .accessibilityIdentifier("wizardSignIn")
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(MAColor.surfaceLowest)
        .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 0.5)
        }
        .shadow(color: MAShadow.tint.opacity(0.06), radius: 4, x: 0, y: 2)
    }

    private func pickCardStyle(picked: Bool) -> some View {
        RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
            .strokeBorder(picked ? MAColor.primary.opacity(0.5) : MAColor.hairline, lineWidth: picked ? 1.2 : 0.5)
    }

    private var folderPickCard: some View {
        driveFolderCard(
            title: "Student Work Folder",
            message: "Choose the Drive folder that holds one PDF per student.",
            folderID: workFolderID,
            folderName: workFolderName,
            identifier: "wizardPickFolder"
        ) {
            pickingWorkFolder = true
        }
    }

    /// One tappable Drive-folder card. The wizard links three folders — student
    /// work, the masters, and where marked papers land — so the row is built
    /// once here and only its labels change.
    private func driveFolderCard(
        title: String,
        message: String,
        folderID: String?,
        folderName: String?,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                        .fill(folderID == nil ? MAColor.surfaceContainer : MAColor.secondaryContainer)
                        .frame(width: 56, height: 56)
                    Image(systemName: folderID == nil ? "folder.badge.plus" : "folder.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(folderID == nil ? MAColor.onSurfaceVariant : MAColor.primary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text(folderName ?? message)
                        .font(.maBodySM)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .lineLimit(2)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text(folderID == nil ? "Choose" : "Change")
                        .font(.maLabelMD)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(MAColor.primary)
            }
            .padding(14)
            .background(MAColor.surfaceLowest)
            .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
            .overlay { pickCardStyle(picked: folderID != nil) }
            .shadow(color: MAShadow.tint.opacity(0.06), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Step 2 — scheme & blank

    private var schemeAndBlankStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                docPickRow(
                    title: "Marking Scheme",
                    message: "The rubric or worked solutions PDF — search all of Drive for it.",
                    symbol: "checklist",
                    pickedName: schemeFileName,
                    action: { pickingScheme = true }
                )
                .accessibilityIdentifier("wizardPickScheme")

                docPickRow(
                    title: "Blank Version",
                    message: "The original paper. It can be filed anywhere in Drive.",
                    symbol: "doc.plaintext",
                    pickedName: blankFileName,
                    action: { pickingBlank = true }
                )
                .accessibilityIdentifier("wizardPickBlank")
            }
            .padding(20)
        }
    }

    private func docPickRow(
        title: String,
        message: String,
        symbol: String,
        pickedName: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                        .fill(pickedName == nil ? MAColor.surfaceContainer : MAColor.secondaryContainer)
                        .frame(width: 56, height: 56)
                    Image(systemName: pickedName == nil ? symbol : "checkmark.circle.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(pickedName == nil ? MAColor.onSurfaceVariant : MAColor.primary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text(pickedName ?? message)
                        .font(.maBodySM)
                        .foregroundStyle(pickedName == nil ? MAColor.onSurfaceVariant : MAColor.onSurface)
                        .lineLimit(2)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text(pickedName == nil ? "Choose" : "Change")
                        .font(.maLabelMD)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(MAColor.primary)
            }
            .padding(14)
            .background(MAColor.surfaceLowest)
            .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
            .overlay { pickCardStyle(picked: pickedName != nil) }
            .shadow(color: MAShadow.tint.opacity(0.06), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.pressable)
    }

    // MARK: Step 3 — details

    /// Two side-by-side cards: mark whole papers, or mark one question across
    /// the class. Sits between the paper language and the AI marking profile.
    private func markingModeOption(_ mode: MarkingMode) -> some View {
        let selected = markingMode == mode
        return Button {
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                markingMode = mode
            }
            MAHaptic.fire(.light)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(mode.title)
                    .font(.maLabelMD)
                    .multilineTextAlignment(.leading)
                Text(mode == .perStudent ? "Student by student" : "Question by question")
                    .font(.maCaption)
                    .foregroundStyle(selected ? MAColor.onSurfaceVariant : MAColor.outline)
            }
            .foregroundStyle(selected ? MAColor.primary : MAColor.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                selected ? MAColor.secondaryContainer.opacity(0.7) : MAColor.surfaceContainer,
                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    .strokeBorder(selected ? MAColor.primary.opacity(0.5) : MAColor.hairline, lineWidth: selected ? 1.2 : 0.6)
            }
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("markingMode-\(mode.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var detailsStep: some View {
        Form {
            Section {
                TextField("Assignment Title", text: $title)
            }
            Section {
                // Segmented: three short titles ("English", "繁體中文", "简体中文")
                // fit at default sizes, and one tap is better than a menu at the
                // point the teacher is about to hand the paper to the AI.
                Picker("Paper Language", selection: $paperLanguage) {
                    ForEach(PaperLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Paper")
            } footer: {
                Text("The language the paper is printed and answered in. It sets what the AI reads, how it reads multiple-choice letters, and the default feedback language.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Section {
                HStack(spacing: 10) {
                    ForEach(MarkingMode.allCases) { mode in
                        markingModeOption(mode)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Marking Order")
            } footer: {
                Text(markingMode.subtitle)
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
            Section {
                Picker("Marking Profile", selection: $selectedProfileID) {
                    Text("None").tag(UUID?.none)
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(UUID?.some(profile.id))
                    }
                }
                Picker("Feedback Language", selection: feedbackLanguageBinding) {
                    Text("Use marking profile").tag(FeedbackLanguage?.none)
                    ForEach(FeedbackLanguage.allCases) { language in
                        Text(language.title).tag(FeedbackLanguage?.some(language))
                    }
                }
            } header: {
                Text("AI Marking")
            }
        }
        .scrollContentBackground(.hidden)
        .onChange(of: paperLanguage) { _, language in
            // A Chinese paper against an English profile would otherwise feed
            // back in English while the picker sat on "Use marking profile",
            // which reads as a bug. Show the language the paper implies — but
            // never overwrite a choice the teacher made, and clear the default
            // again if they go back to an English paper.
            guard !feedbackLanguageChosenByTeacher else { return }
            feedbackLanguageOverride = language.isChinese ? language.defaultFeedbackLanguage : nil
        }
    }

    /// Marks the feedback picker as the teacher's own once they touch it.
    /// The paper-language fill writes the state directly, so it never trips
    /// this and stays clearable.
    private var feedbackLanguageBinding: Binding<FeedbackLanguage?> {
        Binding(
            get: { feedbackLanguageOverride },
            set: { value in
                feedbackLanguageChosenByTeacher = true
                feedbackLanguageOverride = value
            }
        )
    }

    // MARK: Actions

    private func signIn() {
        guard !signingIn else { return }
        signingIn = true
        Task {
            defer { signingIn = false }
            do {
                try await auth.signIn()
            } catch {
                if !AuthService.isUserCancellation(error) {
                    signInError = error.localizedDescription
                }
            }
        }
    }

    private func countPDFs() async {
        guard let folderID = workFolderID else { return }
        checkingFolder = true
        defer { checkingFolder = false }
        let files = (try? await GoogleDriveService.shared.listChildren(of: folderID, mimeType: "application/pdf")) ?? []
        workFolderPDFCount = files.count
    }

    private func create() {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let workID = workFolderID,
              let schemeID = schemeFileID,
              let blankID = blankFileID else { return }

        // The total arrives with the rubric: AssignmentImportPipeline sets it
        // to the sum of the questions the scheme yields.
        let assignment = Assignment(title: trimmed, maxTotal: maxTotal)
        assignment.markingMode = markingMode
        assignment.paperLanguage = paperLanguage
        // Belt and braces: the form's onChange normally fills this in, but a
        // paper created without ever revisiting the Details step must still not
        // fall back to the profile's English default.
        // The form has already applied the paper-language default, and knows
        // whether the teacher replaced it, so the picked value is the answer.
        assignment.feedbackLanguageOverride = feedbackLanguageOverride
        assignment.profile = profiles.first { $0.id == selectedProfileID }
        assignment.classFolder = folder
        folder.assignments.append(assignment)
        modelContext.insert(assignment)
        try? modelContext.save()
        MAHaptic.fire(.light)
        dismiss()

        let spec = AssignmentImportPipeline.Spec(
            workFolderID: workID,
            workFolderName: workFolderName ?? "",
            schemeFileID: schemeID,
            blankFileID: blankID
        )
        Task {
            await AssignmentImportPipeline.run(assignment: assignment, spec: spec, in: modelContext)
        }
    }
}

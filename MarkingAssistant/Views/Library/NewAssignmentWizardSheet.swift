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
    @State private var schemeFolderID: String?
    @State private var schemeFolderName: String?
    @State private var markedFolderID: String?
    @State private var markedFolderName: String?
    @State private var pickingWorkFolder = false
    @State private var pickingSchemeFolder = false
    @State private var pickingMarkedFolder = false
    @State private var pickingScheme = false
    @State private var pickingBlank = false

    // Details
    @State private var title = ""
    @State private var maxTotal: Double = 35
    /// Backs the Max Total field while it's being edited. A value-bound
    /// `TextField` reformats on commit and can leave keystrokes landing in a
    /// stale buffer, which makes backspaces unreliable on the decimal pad.
    @State private var maxTotalText = ""
    @State private var markingMode: MarkingMode = .perStudent
    @State private var selectedProfileID: UUID?
    @FocusState private var maxTotalFocused: Bool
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
            .sheet(isPresented: $pickingSchemeFolder) {
                DriveFolderPickerSheet { folderID, folderName in
                    schemeFolderID = folderID
                    schemeFolderName = folderName
                }
            }
            .sheet(isPresented: $pickingMarkedFolder) {
                DriveFolderPickerSheet { folderID, folderName in
                    markedFolderID = folderID
                    markedFolderName = folderName
                }
            }
            .sheet(isPresented: $pickingScheme) {
                // Start where the masters actually live, so the teacher isn't
                // sent back to the work folder to find the scheme.
                DriveFilePickerSheet(startFolderID: schemeFolderID ?? workFolderID ?? "root") { fileID, fileName in
                    schemeFileID = fileID
                    schemeFileName = fileName
                }
            }
            .sheet(isPresented: $pickingBlank) {
                DriveFilePickerSheet(startFolderID: schemeFolderID ?? workFolderID ?? "root") { fileID, fileName in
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
            // Seed the field buffer from the default total, once.
            if maxTotalText.isEmpty {
                maxTotalText = formattedMarks(maxTotal)
            }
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
            return schemeFolderID != nil && schemeFileID != nil && blankFileID != nil
        case .details:
            return markedFolderID != nil
                && !title.trimmingCharacters(in: .whitespaces).isEmpty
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
                driveFolderCard(
                    title: "Scheme & blank folder",
                    message: "The Drive folder holding the marking scheme and blank paper.",
                    folderID: schemeFolderID,
                    folderName: schemeFolderName,
                    identifier: "wizardSchemeFolder"
                ) {
                    pickingSchemeFolder = true
                }

                docPickRow(
                    title: "Marking Scheme",
                    message: "The rubric or worked solutions PDF.",
                    symbol: "checklist",
                    pickedName: schemeFileName,
                    action: { pickingScheme = true }
                )
                .accessibilityIdentifier("wizardPickScheme")

                docPickRow(
                    title: "Blank Version",
                    message: "The original paper students answered on.",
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
    /// the class. Sits between the scoring field and the AI marking profile.
    /// Keeps a typed total inside the valid range, to one decimal place.
    /// Applied when the field loses focus (and again when the assignment is
    /// created), never mid-keystroke.
    private func clampMarks(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        let rounded = (value * 10).rounded() / 10
        return min(max(rounded, 1), 500)
    }

    /// Parses the Max Total buffer. Returns nil for an empty or not-yet-numeric
    /// buffer so the caller keeps the last committed value instead of guessing.
    private func parsedMarks(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // The decimal pad uses the locale's separator; `Double.init` wants ".".
        let canonical = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(canonical), value.isFinite else { return nil }
        return value
    }

    /// The committed total as the field should display it — no grouping, at
    /// most the one decimal place `clampMarks` keeps.
    private func formattedMarks(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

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
                HStack {
                    Text("Max Total")
                    Spacer()
                    TextField("Max Total", text: $maxTotalText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.maScore(15))
                        .monospacedDigit()
                        .foregroundStyle(MAColor.primary)
                        .frame(maxWidth: 110)
                        .focused($maxTotalFocused)
                        .onChange(of: maxTotalText) { _, text in
                            // Track keystrokes as typed. Rewriting the buffer or
                            // clamping here would fight the keyboard (typing "4"
                            // then "2" must stay "42", never "4.0"); an empty or
                            // half-typed buffer just leaves the value alone.
                            if let parsed = parsedMarks(text) { maxTotal = parsed }
                        }
                        .onChange(of: maxTotalFocused) { _, focused in
                            guard focused else {
                                // Only tidy the value once the field is done —
                                // clamping mid-typing would fight the keyboard.
                                maxTotal = clampMarks(parsedMarks(maxTotalText) ?? maxTotal)
                                maxTotalText = formattedMarks(maxTotal)
                                return
                            }
                            // Tapping the field means "type a new total". A tap
                            // places the caret by x-position, and in a
                            // right-aligned field that lands *before* the digits
                            // — so backspaces did nothing and typing prefixed the
                            // old value ("42" typed over "35" became "4235").
                            // Clearing the buffer makes both gestures mean what
                            // the teacher expects; leaving it empty and tapping
                            // away restores the committed value below.
                            maxTotalText = ""
                        }
                        .accessibilityLabel("Max Total")
                        .accessibilityIdentifier("maxTotalField")
                }
            } header: {
                Text("Scoring")
            } footer: {
                Text("Type the paper's total — half marks are fine.")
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
            } header: {
                Text("AI Marking")
            }
            Section {
                driveFolderCard(
                    title: "Marked papers folder",
                    message: "Choose where marked papers and the CSV are saved in Drive.",
                    folderID: markedFolderID,
                    folderName: markedFolderName,
                    identifier: "wizardMarkedFolder"
                ) {
                    pickingMarkedFolder = true
                }
            } footer: {
                Text("Marked PDFs and the CSV are written here.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
        }
        .scrollContentBackground(.hidden)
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
              let blankID = blankFileID,
              let schemeFolderID,
              let markedFolderID else { return }

        let assignment = Assignment(title: trimmed, maxTotal: clampMarks(maxTotal))
        assignment.markingMode = markingMode
        assignment.driveSchemeFolderId = schemeFolderID
        assignment.driveSchemeFolderName = schemeFolderName
        assignment.driveMarkedFolderId = markedFolderID
        assignment.driveMarkedFolderName = markedFolderName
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
            blankFileID: blankID,
            schemeFolderID: schemeFolderID,
            schemeFolderName: schemeFolderName ?? "",
            markedFolderID: markedFolderID,
            markedFolderName: markedFolderName ?? ""
        )
        Task {
            await AssignmentImportPipeline.run(assignment: assignment, spec: spec, in: modelContext)
        }
    }
}

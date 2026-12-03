import SwiftData
import SwiftUI

/// Create or edit an assignment's basics. The full 3-step wizard (master docs,
/// Drive folder, rubric) extends this sheet in a later stage.
struct AssignmentEditorSheet: View {
    enum Mode {
        case create(ClassFolder)
        case edit(Assignment)
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let mode: Mode

    @Query private var profiles: [MarkingProfile]
    @Query private var classFolders: [ClassFolder]

    @State private var title = ""
    @State private var maxTotal: Double = 35
    @State private var selectedProfileID: UUID?
    /// The language the paper is printed and answered in. Also the only place
    /// an existing assignment can be corrected: the wizard sets it at creation,
    /// this sheet can change it afterwards.
    @State private var paperLanguage: PaperLanguage = .english
    @State private var feedbackLanguageOverride: FeedbackLanguage?
    @FocusState private var titleFocused: Bool
    @FocusState private var maxTotalFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Assignment Title", text: $title)
                        .focused($titleFocused)
                } header: {
                    Text("Title")
                }

                Section {
                    HStack {
                        Text("Max Total")
                        Spacer()
                        TextField("Max Total", value: $maxTotal, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.maScore(15))
                            .monospacedDigit()
                            .foregroundStyle(MAColor.primary)
                            .frame(maxWidth: 110)
                            .focused($maxTotalFocused)
                            .onChange(of: maxTotalFocused) { _, focused in
                                if !focused { maxTotal = clamped(maxTotal) }
                            }
                            .accessibilityLabel("Max Total")
                            .accessibilityIdentifier("maxTotalField")
                    }
                } header: {
                    Text("Scoring")
                } footer: {
                    Text("Type the paper's total — half marks are fine.")
                }

                Section {
                    Picker("Paper Language", selection: $paperLanguage) {
                        ForEach(PaperLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Feedback Language", selection: $feedbackLanguageOverride) {
                        Text("Use marking profile").tag(FeedbackLanguage?.none)
                        ForEach(FeedbackLanguage.allCases) { language in
                            Text(language.title).tag(FeedbackLanguage?.some(language))
                        }
                    }
                } header: {
                    Text("Paper")
                } footer: {
                    Text("The language the paper is printed in. Feedback follows the marking profile unless you choose a language here.")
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
                } footer: {
                    Text(profiles.isEmpty
                        ? "Profiles define tone, rubric emphasis, and feedback language. Create one under Marking Profiles."
                        : "Profiles define tone, rubric emphasis, and feedback language.")
                }
            }
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear(perform: load)
        .onAppear { titleFocused = true }
    }

    private var navigationTitleText: String {
        if case .create = mode { return "New Assignment" }
        return "Edit Assignment"
    }

    private func load() {
        switch mode {
        case .create:
            title = ""
        case .edit(let assignment):
            title = assignment.title
            maxTotal = assignment.maxTotal
            selectedProfileID = assignment.profile?.id
            paperLanguage = assignment.paperLanguage
            feedbackLanguageOverride = assignment.feedbackLanguageOverride
        }
    }

    /// Keeps a typed total inside the valid range, to one decimal place.
    private func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        let rounded = (value * 10).rounded() / 10
        return min(max(rounded, 1), 500)
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let profile = profiles.first { $0.id == selectedProfileID }
        let total = clamped(maxTotal)

        switch mode {
        case .create(let folder):
            let assignment = Assignment(title: trimmed, maxTotal: total, paperLanguage: paperLanguage)
            assignment.profile = profile
            assignment.feedbackLanguageOverride = feedbackLanguageOverride
            folder.assignments.append(assignment)
            MAHaptic.fire(.light)
        case .edit(let assignment):
            assignment.title = trimmed
            assignment.maxTotal = total
            assignment.profile = profile
            assignment.paperLanguage = paperLanguage
            assignment.feedbackLanguageOverride = feedbackLanguageOverride
        }
        dismiss()
    }
}

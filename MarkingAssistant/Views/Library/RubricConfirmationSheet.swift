import SwiftData
import SwiftUI

/// Teacher review of AI-extracted question specs before marking starts.
struct RubricConfirmationSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let assignment: Assignment

    var body: some View {
        NavigationStack {
            Group {
                if assignment.questionSpecs.isEmpty {
                    EmptyStateView(
                        symbol: "list.bullet.rectangle",
                        title: "No Questions Extracted",
                        message: "The AI could not find questions. Check that both documents are the right files, then extract again."
                    )
                } else {
                    List {
                        Section {
                            ForEach(sortedSpecs) { spec in
                                SpecRow(spec: spec)
                            }
                        } header: {
                            rubricSummaryHeader
                        } footer: {
                            Text("Marks land beside each answer on the paper. Confirm to save the rubric and start marking.")
                        }
                    }
                }
            }
            .navigationTitle("Confirm Rubric")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Confirm & Start Marking") {
                        confirm()
                    }
                    .fontWeight(.semibold)
                    .disabled(assignment.questionSpecs.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    /// Summary header: total questions + total marks in one row.
    private var rubricSummaryHeader: some View {
        HStack(spacing: 8) {
            Label(
                "\(assignment.questionSpecs.count) questions",
                systemImage: "list.bullet.rectangle"
            )
            .font(.maLabelMD)
            Spacer()
            Text("\(Format.mark(assignment.questionSpecs.map(\.maxMark).reduce(0, +))) marks total")
                .font(.maScore(14))
                .foregroundStyle(MAColor.primary)
        }
        .padding(.vertical, 2)
    }

    private var sortedSpecs: [QuestionSpec] {
        assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func confirm() {
        QuestionRefRepair.canonicalise(assignment)
        assignment.schemeStatus = .ready
        MAHaptic.fire(.success)
        dismiss()
        // Kick off marking for queued submissions right away.
        Task {
            await MarkingQueueActor.shared.processQueued(assignment: assignment, in: modelContext)
        }
    }
}

private struct SpecRow: View {
    @Bindable var spec: QuestionSpec

    /// Corrects symbols as they are typed — iOS would otherwise write "©"
    /// for "(c)" and the row would stop matching its paper.
    private var refBinding: Binding<String> {
        Binding(
            get: { spec.questionRef },
            set: { spec.questionRef = QuestionRef.typing($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Ref", text: refBinding)
                    .font(.maScore(14))
                    .frame(width: 56)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(MAColor.secondaryContainer, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
                    .foregroundStyle(MAColor.primary)
                Spacer()
                Stepper(value: $spec.maxMark, in: 0.5...50, step: 0.5) {
                    Text("\(Format.mark(spec.maxMark)) marks")
                        .font(.maScore(14))
                        .foregroundStyle(MAInk.pen)
                }
                .fixedSize()
            }

            TextField("Question text", text: $spec.questionText, axis: .vertical)
                .font(.maBodySM)
                .lineLimit(1...3)

            TextField("Marking criteria", text: $spec.markingCriteria, axis: .vertical)
                .font(.maBodySM)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .lineLimit(1...3)
        }
        .padding(.vertical, 4)
    }
}

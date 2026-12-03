import SwiftData
import SwiftUI

/// Editable rubric and full score for the marking setup sidebar.
struct RubricEditorContent: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let assignment: Assignment
    let onConfirm: () -> Void

    /// Backs the total field while it is being typed. A value-bound field
    /// reformats on commit and makes backspacing unreliable on a decimal pad.
    @State private var totalText = ""
    @FocusState private var totalFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                totalCard

                if let session = assignment.schemeClarification, !session.questions.isEmpty {
                    clarificationsCard(session)
                }

                if assignment.questionSpecs.isEmpty {
                    EmptyStateView(
                        symbol: "list.bullet.rectangle",
                        title: "No Questions Extracted",
                        message: "The AI could not find questions. Check that both documents are the right files, then extract again."
                    )
                } else {
                    ForEach(sortedSpecs) { spec in
                        SpecRow(spec: spec)
                            .padding(14)
                            .background(
                                MAColor.surfaceLowest,
                                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                                    .strokeBorder(MAColor.hairline, lineWidth: 1)
                            }
                    }

                    Text("Marks land beside each answer on the paper.")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .padding(.top, 4)

                    if assignment.schemeStatus == .needsConfirmation,
                       !assignment.hasPendingSchemeQuestions {
                        Button {
                            confirm()
                        } label: {
                            Label("Confirm & Start Marking", systemImage: "checkmark.circle.fill")
                                .font(.maLabelMD)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MAColor.primary)
                        .controlSize(.large)
                        .padding(.top, 8)
                        .accessibilityIdentifier("confirmRubric")
                    }
                }
            }
            .padding(16)
        }
        .onAppear(perform: seedTotalField)
        .onChange(of: assignment.maxTotal) { _, value in
            // Keep the buffer honest when the total changes from elsewhere
            // (a fresh extraction while this pane is open).
            guard !totalFocused else { return }
            totalText = value > 0 ? Format.mark(value) : ""
        }
    }

    // MARK: Scheme clarifications (read-only)

    private func clarificationsCard(_ session: SchemeClarificationSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Scheme Clarifications", systemImage: "questionmark.bubble")
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                Spacer(minLength: 8)
                if session.isSubmitted {
                    Label("Locked", systemImage: "lock.fill")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(MAColor.surfaceContainer, in: Capsule())
                } else {
                    Text("\(session.questions.count) pending")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.warning)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(MAColor.warningContainer, in: Capsule())
                }
            }

            if session.isPending {
                Text("Answer the AI's marking scheme questions from the assignment screen before marking starts.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(session.questions) { question in
                        if let answer = session.answer(for: question.id), answer.isComplete {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(question.trimmedQuestionRef.map { "Q\(QuestionRef.display($0))" } ?? "Whole Paper")
                                        .font(.maCaption)
                                        .foregroundStyle(MAColor.primary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(MAColor.secondaryContainer, in: Capsule())
                                    if answer.isOther {
                                        Text("Custom")
                                            .font(.maCaption)
                                            .foregroundStyle(MAColor.onSurfaceVariant)
                                    }
                                }
                                Text(question.question)
                                    .font(.maCaption)
                                    .foregroundStyle(MAColor.onSurfaceVariant)
                                Text(answer.resolvedText(for: question))
                                    .font(.maBodySM)
                                    .foregroundStyle(MAColor.onSurface)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                MAColor.surface,
                                in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                            )
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(
            MAColor.surfaceLowest,
            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 1)
        }
        .accessibilityIdentifier("rubricSchemeClarifications")
    }

    // MARK: Full score

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    "\(assignment.questionSpecs.count) questions",
                    systemImage: "list.bullet.rectangle"
                )
                .font(.maLabelMD)
                if multipleChoiceCount > 0 {
                    Text("\(multipleChoiceCount) MC")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(MAColor.secondaryContainer, in: Capsule())
                        .accessibilityLabel("\(multipleChoiceCount) multiple choice")
                }
            }

            HStack(spacing: 8) {
                Text("Full score")
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                Spacer(minLength: 8)
                TextField("Total", text: $totalText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.maScore(15))
                    .monospacedDigit()
                    .foregroundStyle(MAColor.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(width: 78)
                    .background(
                        MAColor.surfaceLow,
                        in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                            .strokeBorder(
                                totalFocused ? MAColor.primary : MAColor.outlineVariant.opacity(0.6),
                                lineWidth: totalFocused ? 1.5 : 1
                            )
                    }
                    .focused($totalFocused)
                    .onChange(of: totalText) { _, text in
                        // Track keystrokes; an empty or half-typed buffer
                        // leaves the stored total alone.
                        if let value = Self.decimal(text), value > 0 {
                            assignment.maxTotal = value
                        }
                    }
                    .onChange(of: totalFocused) { _, focused in
                        guard !focused else { return }
                        totalText = assignment.maxTotal > 0 ? Format.mark(assignment.maxTotal) : ""
                    }
                    .accessibilityLabel("Full score")
                    .accessibilityIdentifier("rubricTotalField")
                Text("marks")
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }

            if !assignment.questionSpecs.isEmpty,
               abs(assignment.maxTotal - rubricTotal) > 0.001 {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(MAColor.warning)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Suggested full score")
                            .font(.maCaption)
                            .foregroundStyle(MAColor.onSurfaceVariant)
                            .lineLimit(1)
                        Text("\(Format.mark(rubricTotal)) marks")
                            .font(.maScore(14))
                            .monospacedDigit()
                            .foregroundStyle(MAColor.onSurface)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Spacer(minLength: 6)

                    Button {
                        totalFocused = false
                        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
                            assignment.maxTotal = rubricTotal
                            totalText = Format.mark(rubricTotal)
                        }
                        MAHaptic.fire(.success)
                    } label: {
                        Text("Replace")
                            .font(.maLabelSM)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MAColor.primary)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                    .fixedSize()
                    .accessibilityLabel("Replace full score with \(Format.mark(rubricTotal)) marks")
                    .accessibilityIdentifier("useRubricTotal")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    MAColor.warningContainer,
                    in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                        .strokeBorder(MAColor.warning.opacity(0.25), lineWidth: 1)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .background(
            MAColor.surfaceLowest,
            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 1)
        }
    }

    private var rubricTotal: Double {
        assignment.questionSpecs.map(\.maxMark).reduce(0, +)
    }

    private var multipleChoiceCount: Int {
        assignment.questionSpecs.filter(rowIsMultipleChoice).count
    }

    private var sortedSpecs: [QuestionSpec] {
        assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func seedTotalField() {
        totalText = assignment.maxTotal > 0 ? Format.mark(assignment.maxTotal) : ""
    }

    /// "4.5", "4,5" and "4." all read as what the teacher meant to type.
    private static func decimal(_ text: String) -> Double? {
        let cleaned = text
            .replacingOccurrences(of: ",", with: ".")
            .filter { "0123456789.".contains($0) }
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned)
    }

    private func confirm() {
        QuestionRefRepair.canonicalise(assignment)
        assignment.schemeStatus = .ready
        MAHaptic.fire(.success)
        onConfirm()
    }
}

// MARK: - One question row

private struct SpecRow: View {
    @Bindable var spec: QuestionSpec

    /// Writes the kind through the model's raw string, and drops the key when
    /// the row becomes a written answer: a leftover "A" would otherwise be
    /// sent to the marker as the scheme's answer for a written question.
    private var kindBinding: Binding<QuestionKind> {
        Binding(
            get: { spec.questionKind },
            set: { kind in
                spec.questionKind = kind
                if kind == .shortAnswer { spec.answerKey = "" }
            }
        )
    }

    /// One A to E letter, uppercased. The scheme's key is a single letter, so
    /// anything the keyboard or the pasteboard adds past it is dropped rather
    /// than stored and compared.
    private var answerKeyBinding: Binding<String> {
        Binding(
            get: { spec.answerKey },
            set: { raw in
                let letters = raw.uppercased().filter { ("A"..."E").contains($0) }
                spec.answerKey = String(letters.prefix(1))
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // `PlainRefField`, not a stock `TextField`: iOS Smart
                // Punctuation and Text Replacement turn a typed `(c)` into
                // `©` before the binding sees it, and the row then stops
                // matching its paper. The field folds the symbol itself.
                PlainRefField(text: $spec.questionRef, placeholder: "Ref", fontSize: 14)
                    .frame(width: 66, height: 30)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        MAColor.secondaryContainer,
                        in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    )
                    .accessibilityIdentifier("ref-\(spec.questionRef)")

                Spacer()

                Stepper(value: $spec.maxMark, in: 0.5...50, step: 0.5) {
                    Text("\(Format.mark(spec.maxMark)) marks")
                        .font(.maScore(14))
                        .foregroundStyle(MAInk.pen)
                }
                .fixedSize()
            }

            Picker("Question kind", selection: kindBinding) {
                ForEach(QuestionKind.allCases) { kind in
                    Text(kind.shortTitle).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Question kind")
            .accessibilityIdentifier("kind-\(spec.questionRef)")

            if rowIsMultipleChoice(spec) {
                HStack(spacing: 8) {
                    Text("Answer key")
                        .font(.maBodySM)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                    TextField("Answer key", text: answerKeyBinding)
                        .font(.maScore(14))
                        .multilineTextAlignment(.center)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .foregroundStyle(MAColor.primary)
                        .frame(width: 44, height: 44)
                        .background(
                            MAColor.secondaryContainer,
                            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                        )
                        .accessibilityLabel("Answer key")
                    Spacer()
                }
            }

            TextField("Question text", text: $spec.questionText, axis: .vertical)
                .font(.maBodySM)
                .lineLimit(1...3)

            TextField("Marking criteria", text: $spec.markingCriteria, axis: .vertical)
                .font(.maBodySM)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .lineLimit(1...3)
        }
    }
}

/// Whether the marker will compare this row as a letter. Explicit multiple
/// choice, or, under `.auto`, the one-mark, one-letter shape the extractor has
/// always been read with. Shared by the row's answer-key field and the sheet's
/// MC count so the two can never disagree.
private func rowIsMultipleChoice(_ spec: QuestionSpec) -> Bool {
    switch spec.questionKind {
    case .multipleChoice:
        return true
    case .shortAnswer:
        return false
    case .auto:
        // The same two ways the marker finds a key: a declared one, or the old
        // one-mark/one-letter rule, which reads modelAnswer, as every rubric
        // written before 1.3 does. This pane is where a wrong key is meant to
        // be caught, so it must not hide the field the marker still uses.
        return MultipleChoiceMarker.letter(in: spec.answerKey) != nil
            || MultipleChoiceMarker.isMultipleChoice(
                modelAnswer: spec.modelAnswer,
                maxMark: spec.maxMark
            )
    }
}

import SwiftData
import SwiftUI

/// Interactive multiple-choice Q&A sheet where the teacher resolves ambiguities
/// and unstated grading preferences spotted by the AI after reading the marking
/// scheme. Every question highlights one recommended option and always offers
/// an "Other" free-text choice. Once submitted, answers are locked.
struct SchemeClarificationSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let assignment: Assignment
    let onSubmitted: () -> Void

    /// Selected option id per question id. `otherToken` represents the "Other" choice.
    @State private var selections: [String: String] = [:]
    @State private var customTexts: [String: String] = [:]

    private static let otherToken = "__other__"

    private var session: SchemeClarificationSession? {
        assignment.schemeClarification
    }

    private var questions: [SchemeQuestion] {
        session?.questions ?? []
    }

    private var answeredCount: Int {
        questions.filter(isQuestionAnswered).count
    }

    private var allAnswered: Bool {
        !questions.isEmpty && answeredCount == questions.count
    }

    private var submitButtonTitle: String {
        if assignment.markingMode == .perQuestion, !assignment.hasCompleteCropLayout {
            return "Submit & Continue"
        }
        return "Submit & Start Marking"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerCard

                        ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                            questionCard(question, number: index + 1)
                        }
                    }
                    .padding(20)
                }

                Divider().overlay(MAColor.paperSeam)
                footerBar
            }
            .background(MAColor.surface)
            .navigationTitle("Marking Scheme Questions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Later") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("schemeClarificationSheet")
    }

    // MARK: - Header

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(MAColor.primary)
                    .padding(10)
                    .background(MAColor.secondaryContainer, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text("A few quick checks before marking")
                        .font(.maHeadlineSM)
                        .foregroundStyle(MAColor.onSurface)
                    Text("The AI spotted \(questions.count == 1 ? "an item" : "\(questions.count) items") in the marking scheme that could be interpreted more than one way. Your choices will guide every paper in this assignment.")
                        .font(.maBodySM)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                }
            }

            HStack(spacing: 12) {
                Text("\(answeredCount) of \(questions.count) answered")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .monospacedDigit()

                Spacer()

                Button {
                    applyAllRecommended()
                } label: {
                    Label("Use All Recommended", systemImage: "sparkles")
                        .font(.maLabelSM)
                }
                .buttonStyle(.bordered)
                .tint(MAColor.primary)
                .accessibilityIdentifier("useAllRecommended")
            }
        }
        .padding(16)
        .background(
            MAColor.surfaceLowest,
            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 1)
        }
    }

    // MARK: - Question Card

    private func questionCard(_ question: SchemeQuestion, number: Int) -> some View {
        let selected = selections[question.id]
        let isOtherSelected = selected == Self.otherToken

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("\(number)")
                    .font(.maLabelSM)
                    .foregroundStyle(MAColor.onPrimary)
                    .frame(width: 24, height: 24)
                    .background(MAColor.primary, in: Circle())

                Text(question.trimmedQuestionRef.map { "Q\(QuestionRef.display($0))" } ?? "Whole Paper")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MAColor.secondaryContainer, in: Capsule())

                Spacer()

                if isQuestionAnswered(question) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MAInk.full)
                        .font(.system(size: 16))
                        .accessibilityLabel("Answered")
                }
            }

            Text(question.question)
                .font(.maLabelMD)
                .foregroundStyle(MAColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)

            if let context = question.trimmedContext {
                Text(context)
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                ForEach(question.options) { option in
                    optionRow(
                        title: option.label,
                        detail: option.detail,
                        isRecommended: question.isRecommended(option),
                        isSelected: selected == option.id
                    ) {
                        selectOption(option.id, for: question.id)
                    }
                    .accessibilityIdentifier("schemeOption_\(question.id)_\(option.id)")
                }

                // Always offer an "Other" choice so teachers can type their own instruction.
                VStack(alignment: .leading, spacing: 8) {
                    optionRow(
                        title: "Other",
                        detail: isOtherSelected ? nil : "Type your own marking instruction",
                        isRecommended: false,
                        isSelected: isOtherSelected
                    ) {
                        selectOption(Self.otherToken, for: question.id)
                    }
                    .accessibilityIdentifier("schemeOption_\(question.id)_other")

                    if isOtherSelected {
                        TextField(
                            "Type your instruction for the AI…",
                            text: customTextBinding(for: question.id),
                            axis: .vertical
                        )
                        .font(.maBodySM)
                        .lineLimit(2...5)
                        .padding(12)
                        .background(
                            MAColor.surfaceLow,
                            in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                                .strokeBorder(MAColor.primary.opacity(0.45), lineWidth: 1)
                        }
                        .accessibilityIdentifier("schemeOtherField_\(question.id)")
                    }
                }
            }
        }
        .padding(16)
        .background(
            MAColor.surfaceLowest,
            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 1)
        }
    }

    private func optionRow(
        title: String,
        detail: String?,
        isRecommended: Bool,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? MAColor.primary : MAColor.outline)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.maBodyMD)
                            .foregroundStyle(MAColor.onSurface)
                            .multilineTextAlignment(.leading)

                        if isRecommended {
                            Text("Recommended")
                                .font(.maCaption)
                                .foregroundStyle(MAColor.primary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(MAColor.secondaryContainer, in: Capsule())
                        }
                    }

                    if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !detail.isEmpty {
                        Text(detail)
                            .font(.maCaption)
                            .foregroundStyle(MAColor.onSurfaceVariant)
                            .multilineTextAlignment(.leading)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(12)
            .background(
                isSelected ? MAColor.inkWash : MAColor.surface,
                in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
                    .strokeBorder(
                        isSelected ? MAColor.primary : MAColor.hairline,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footerBar: some View {
        VStack(spacing: 8) {
            Text("Answers are locked once submitted and applied to all papers in this assignment.")
                .font(.maCaption)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .multilineTextAlignment(.center)

            Button {
                submit()
            } label: {
                Label(submitButtonTitle, systemImage: "checkmark.circle.fill")
                    .font(.maLabelMD)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(MAColor.primary)
            .controlSize(.large)
            .disabled(!allAnswered)
            .accessibilityIdentifier("submitSchemeClarifications")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(MAColor.surfaceLowest)
    }

    // MARK: - Actions & Helpers

    private func selectOption(_ optionId: String, for questionId: String) {
        MAHaptic.fire(.light)
        selections[questionId] = optionId
    }

    private func customTextBinding(for questionId: String) -> Binding<String> {
        Binding(
            get: { customTexts[questionId] ?? "" },
            set: { customTexts[questionId] = $0 }
        )
    }

    private func isQuestionAnswered(_ question: SchemeQuestion) -> Bool {
        guard let selected = selections[question.id] else { return false }
        if selected == Self.otherToken {
            let typed = customTexts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !typed.isEmpty
        }
        return true
    }

    private func applyAllRecommended() {
        MAHaptic.fire(.light)
        for question in questions {
            if let recommended = question.recommendedOption {
                selections[question.id] = recommended.id
            }
        }
    }

    private func submit() {
        guard var current = session, current.isPending, allAnswered else { return }
        let recorded: [SchemeQuestionAnswer] = current.questions.map { question in
            let selected = selections[question.id]
            if selected == Self.otherToken {
                return SchemeQuestionAnswer(
                    questionId: question.id,
                    selectedOptionId: nil,
                    customText: customTexts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            return SchemeQuestionAnswer(
                questionId: question.id,
                selectedOptionId: selected,
                customText: nil
            )
        }
        current.answers = recorded
        current.submittedAt = Date()
        assignment.schemeClarification = current
        assignment.schemeStatus = .ready
        try? modelContext.save()
        MAHaptic.fire(.success)
        dismiss()
        onSubmitted()
    }
}

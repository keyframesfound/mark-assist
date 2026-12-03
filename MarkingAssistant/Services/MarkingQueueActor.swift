import Foundation
import SwiftData
import UIKit

/// Background queue that marks submissions, two at a time (plan §5.2).
/// The teacher can pause it — dispatching stops and the ≤2 in-flight jobs
/// finish naturally — and resume later with the same call that starts a run.
actor MarkingQueueActor {
    static let shared = MarkingQueueActor()

    private var isRunning = false
    private var isPaused = false
    /// A Resume tap that arrived while the paused run was still finishing its
    /// in-flight papers. The run restarts the queue as soon as it unwinds.
    private var wantsRestart = false
    private var activeAssignmentID: UUID?
    private var completedCount = 0
    private var totalCount = 0
    private let maxConcurrent = 2

    /// Stops dispatching new jobs. In-flight papers finish naturally; the
    /// banner flips to Resume straight away rather than waiting for them.
    func pause() {
        isPaused = true
        guard isRunning, let id = activeAssignmentID else { return }
        let done = completedCount
        let total = totalCount
        Task { @MainActor in
            MarkingQueueMonitor.shared.setPhase(.paused(done: done, total: total), for: id)
        }
    }

    /// Marks all queued submissions of an assignment, then updates statuses
    /// on the main actor. Reports progress back through the closure and to
    /// `MarkingQueueMonitor`. Re-entry while paused clears the pause and
    /// continues with whatever is still queued.
    func processQueued(
        assignment: Assignment,
        in context: ModelContext,
        progress: (@MainActor (Int, Int) -> Void)? = nil
    ) async {
        guard !isRunning else {
            // Resume tapped while the paused run is still draining. Clear the
            // pause and ask it to pick the queue back up when it ends.
            if isPaused {
                isPaused = false
                wantsRestart = true
            }
            return
        }
        isRunning = true
        isPaused = false
        wantsRestart = false
        defer { isRunning = false }

        // A previous session (or a paused run killed by relaunch) can leave
        // rows stuck in `.marking` — they were dispatched but never finished.
        let stale = assignment.submissions.filter { $0.status == .marking }
        if !stale.isEmpty {
            await MainActor.run {
                for submission in stale {
                    submission.status = .queued
                }
            }
        }

        // Without a credential every paper would be dispatched and come back
        // 401, turning a missing setting into a class full of failures. Stop
        // before dispatch: the rows stay queued and the root view asks for a
        // key.
        let config = AIProviderConfig.current()
        if !MarkingProviderFactory.usesMockProvider, let error = config.setupError {
            await MainActor.run {
                MarkingQueueMonitor.shared.setPhase(.idle, for: assignment.id)
                if case .missingAPIKey = error {
                    MarkingQueueMonitor.shared.requireAPIKey()
                } else {
                    assignment.lastPipelineError = error.localizedDescription
                }
            }
            return
        }

        // The papers themselves leave the device on the first dispatch, so the
        // teacher has to agree before it happens — not after. Same shape as the
        // key guard above: nothing is dispatched, nothing is failed, the rows
        // stay queued and the root view asks.
        // Consent belongs to the provider that will receive the pages, not
        // to the app as a whole.
        guard MarkingProviderFactory.usesMockProvider
            || AIConsent.isGranted(for: config.connection, destination: config.destination) else {
            await MainActor.run { MarkingQueueMonitor.shared.requireAIConsent() }
            return
        }

        let queued = assignment.submissions.filter { $0.status == .queued }
        guard !queued.isEmpty else {
            await MainActor.run {
                MarkingQueueMonitor.shared.setPhase(.idle, for: assignment.id)
            }
            return
        }

        let provider = MarkingProviderFactory.make(config: config)
        let rubric = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }.map { spec in
            ExtractedQuestion(
                questionRef: spec.questionRef,
                blankPageIndex: spec.blankPageIndex,
                anchorX: spec.anchorX,
                anchorY: spec.anchorY,
                questionText: spec.questionText,
                markingCriteria: spec.markingCriteria,
                modelAnswer: spec.modelAnswer,
                maxMark: spec.maxMark,
                questionKindRaw: spec.questionKind.rawValue,
                answerKey: spec.answerKey.isEmpty ? nil : spec.answerKey
            )
        }

        let profileMarkdown = Self.markingInstructions(
            for: assignment.profile,
            clarification: assignment.schemeClarification
        )
        // The paper's own language decides when neither the profile nor an
        // override does — and a Chinese paper is marked as Chinese without a
        // second setting on every assignment.
        let feedbackLanguage = assignment.effectiveFeedbackLanguage.rawValue
        let paperLanguage = assignment.paperLanguage
        let mcFeedbackLanguage = Self.multipleChoiceFeedbackLanguage(for: assignment)
        let layoutMode = assignment.layoutMode.rawValue
        let assignmentID = assignment.id

        await MainActor.run {
            UIApplication.shared.isIdleTimerDisabled = true
            MarkingQueueMonitor.shared.setPhase(.marking(done: 0, total: queued.count), for: assignmentID)
        }
        defer {
            Task { @MainActor in
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }

        var completed = 0
        let total = queued.count
        activeAssignmentID = assignmentID
        completedCount = 0
        totalCount = total

        await withTaskGroup(of: Void.self) { group in
            var iterator = queued.makeIterator()
            var finished = false

            // Seed up to maxConcurrent jobs. Snapshot model values first —
            // SwiftData models are main-actor bound.
            func addNext(_ group: inout TaskGroup<Void>) async {
                guard !isPaused, let submission = iterator.next() else {
                    finished = true
                    return
                }
                let submissionID = submission.id
                let studentName = submission.studentName
                let pdfRelativePath = submission.localPdfRelativePath
                let pageCount = submission.pages.count
                await MainActor.run {
                    submission.status = .marking
                }
                group.addTask {
                    // No page images means there is nothing to recognise or
                    // send — that is a missing paper, not a provider failure.
                    let payloads = MarkingPayload.pagePayloads(
                        relativeDir: pdfRelativePath,
                        pageCount: nil
                    )
                    let hasPages = !payloads.isEmpty
                    var output: MarkingOutput?
                    var failure: Error?
                    if hasPages {
                        do {
                            output = try await provider.markSubmission(
                                studentPages: payloads,
                                layoutMode: layoutMode,
                                rubric: rubric,
                                profileMarkdown: profileMarkdown,
                                feedbackLanguage: feedbackLanguage,
                                studentName: studentName,
                                paperLanguage: paperLanguage
                            )
                        } catch {
                            // Keep the reason: "busy", "out of credit" and
                            // "bad key" need different responses from the
                            // teacher, and only one of them is a setting.
                            failure = error
                        }
                        // A multiple-choice answer is one letter, and the
                        // scheme's key is one letter: comparing them is exact.
                        // Written questions are left as the model marked them.
                        if let marked = output {
                            output = MultipleChoiceMarker.apply(
                                to: marked,
                                rubric: rubric,
                                feedbackLanguage: mcFeedbackLanguage
                            )
                        }
                    }

                    // OCR ground truth for anchor placement — off-main while
                    // the marking result is already in hand.
                    let ocrPages: [OCRPageResult] = output != nil
                        ? LocalOCRService.shared.loadResults(
                            directory: FileStorageManager.shared.resolve(pdfRelativePath).deletingLastPathComponent(),
                            pageCount: pageCount)
                        : []

                    await MainActor.run {
                        guard let target = assignment.submissions.first(where: { $0.id == submissionID }) else { return }
                        guard let output else {
                            target.status = .failed
                            target.errorMessage = hasPages
                                ? MarkingFailure.describe(failure)
                                : "No pages were found in this paper. Refresh from Drive, or upload the PDF again."
                            return
                        }
                        // The rubric has the final say on which rows exist
                        // and what each is out of — not the model.
                        let graded = Self.validated(output.questions, rubric: rubric)
                        guard !graded.isEmpty else {
                            target.status = .failed
                            target.errorMessage = "Gemini returned no usable marks for this paper. Try marking it again."
                            return
                        }
                        let placements = AnchorPlacementService.place(
                            questions: graded,
                            rubric: rubric,
                            ocrPages: ocrPages,
                            pageCount: pageCount,
                            layoutMode: LayoutMode(rawValue: layoutMode) ?? .onWorksheet
                        )
                        target.results = []
                        let rubricRefs = rubric.map(\.questionRef)
                        for (marked, placement) in zip(graded, placements) {
                            let result = QuestionResult(
                                questionRef: QuestionRef.resolve(marked.questionRef, among: rubricRefs),
                                questionSpecId: nil,
                                pageIndex: placement.pageIndex,
                                anchorX: placement.anchorX,
                                anchorY: placement.anchorY,
                                aiMark: marked.awardedMark,
                                maxMark: marked.maxMark,
                                aiFeedback: MarkingFeedback.compact(marked.feedback),
                                confidence: MarkingConfidence(rawValue: marked.confidence) ?? .medium,
                                state: .suggested
                            )
                            result.submission = target
                            target.results.append(result)
                        }
                        target.overallComment = output.overallComment
                        target.totalAIMark = graded.map(\.awardedMark).reduce(0, +)
                        target.status = .needsReview
                        // A question the model skipped needs a row of its own:
                        // otherwise it cannot be reviewed and cannot stop the
                        // paper looking finished.
                        SubmissionProgress.backfillMissingResults(in: target)
                    }
                }
            }

            // Fill the pipe, then keep it full: one new paper each time one
            // finishes. The width comes from `MarkingConcurrency` rather than
            // a hard-coded pair.
            for _ in 0..<MarkingConcurrency.limit where !finished {
                await addNext(&group)
            }

            while await group.next() != nil {
                completed += 1
                completedCount = completed
                if let progress {
                    await MainActor.run { progress(completed, total) }
                }
                let pausedNow = isPaused
                await MainActor.run {
                    let phase: MarkingQueueMonitor.Phase = pausedNow
                        ? .paused(done: completed, total: total)
                        : .marking(done: completed, total: total)
                    MarkingQueueMonitor.shared.setPhase(phase, for: assignmentID)
                }
                await addNext(&group)
            }
        }

        let pausedAtEnd = isPaused
        let restart = wantsRestart && !pausedAtEnd
        wantsRestart = false
        activeAssignmentID = nil
        await MainActor.run {
            if pausedAtEnd, completed < total {
                MarkingQueueMonitor.shared.setPhase(.paused(done: completed, total: total), for: assignmentID)
            } else {
                MarkingQueueMonitor.shared.setPhase(.idle, for: assignmentID)
            }
        }

        // A Resume tapped during the wind-down: continue with whatever is
        // still queued, now that this run has released the queue.
        if restart {
            Task { await processQueued(assignment: assignment, in: context, progress: progress) }
        }
    }

    /// The script the deterministic multiple-choice line is written in.
    ///
    /// It follows what the teacher asked the prompt to write in — an English
    /// override on a Chinese paper must not produce 「選 C」 beside marks
    /// commented on in English — and falls back to the paper's own script when
    /// the setting is "match the student", because a chosen letter has no
    /// student sentence to match.
    private static func multipleChoiceFeedbackLanguage(for assignment: Assignment) -> PaperLanguage {
        switch assignment.effectiveFeedbackLanguage {
        case .english: .english
        case .traditionalChinese: .traditionalChinese
        case .simplifiedChinese: .simplifiedChinese
        case .matchStudent: assignment.paperLanguage
        }
    }

    // MARK: Grading output validation

    /// The model's rows after the rubric has had the final say.
    ///
    /// A ref the model invented is dropped: persisted, it becomes a result row
    /// with no question behind it — unmarkable, unreviewable, and missing from
    /// the scheme it claims to answer. An awarded mark is clamped into
    /// `0...maxMark` from the *rubric*, because a model that answers "7 out of
    /// 5" must not lift a paper above the question's ceiling. A missing rubric
    /// question is still the backfill pass's job, not this one's; a paper whose
    /// assignment has no rubric yet has nothing to validate against, so it
    /// passes through untouched.
    static func validated(
        _ questions: [MarkedQuestion],
        rubric: [ExtractedQuestion]
    ) -> [MarkedQuestion] {
        guard !rubric.isEmpty else { return questions }
        let refs = rubric.map(\.questionRef)
        let specs = Dictionary(rubric.map { ($0.questionRef, $0) }, uniquingKeysWith: { first, _ in first })
        let normalized = questions.compactMap { marked -> MarkedQuestion? in
            let resolved = QuestionRef.resolve(marked.questionRef, among: refs)
            guard let spec = specs[resolved] else {
                return nil
            }
            let ceiling = max(spec.maxMark, 0)
            let awarded = marked.awardedMark.isFinite
                ? min(max(marked.awardedMark, 0), ceiling)
                : 0
            return MarkedQuestion(
                questionRef: resolved,
                pageIndex: marked.pageIndex,
                anchorX: marked.anchorX,
                anchorY: marked.anchorY,
                awardedMark: awarded,
                maxMark: spec.maxMark,
                feedback: marked.feedback,
                confidence: marked.confidence,
                selectedOption: marked.selectedOption
            )
        }
        let alternatives = Dictionary(grouping: normalized, by: \.questionRef)
        var seen: Set<String> = []
        return normalized.filter { row in
            guard seen.insert(row.questionRef).inserted else { return false }
            // Identical grades can be folded together. Disagreement leaves a
            // manual review row through the existing missing-mark path.
            return alternatives[row.questionRef]?.allSatisfy {
                $0.awardedMark == row.awardedMark && $0.selectedOption == row.selectedOption
            } == true
        }
    }

    /// The teacher's profile instructions, the guide distilled from uploaded
    /// past marking schemes, and any locked teacher clarifications for this
    /// assignment. Each sits under its own heading so the model knows what
    /// applies broadly versus what the teacher decided for this paper.
    static func markingInstructions(
        for profile: MarkingProfile?,
        clarification: SchemeClarificationSession? = nil
    ) -> String {
        var sections: [String] = []
        let instructions = profile?.contentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !instructions.isEmpty {
            sections.append(instructions)
        }
        let reference = profile?.referenceGuidance.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !reference.isEmpty {
            sections.append("""
            ## REFERENCE GUIDE DISTILLED FROM PAST MARKING SCHEMES
            Follow these conventions from previous years' schemes where they agree with the \
            confirmed rubric. The rubric and its max marks always take precedence.

            \(reference)
            """)
        }
        if let clarificationSection = clarification?.formattedPromptSection(),
           !clarificationSection.isEmpty {
            sections.append(clarificationSection)
        }
        return sections.joined(separator: "\n\n")
    }
}

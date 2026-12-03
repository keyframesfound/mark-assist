import Foundation

/// Decides whether a paper has really finished marking.
///
/// "Every result row we happen to have is decided" was the old test, and it
/// lied twice: a model that returned four of eight questions made a paper look
/// finished the moment those four were accepted, and a paper whose rows were
/// all rejected-but-unmarked stayed "Needs Review" for ever. Completion is a
/// property of the paper, not of the rows: every question in the rubric needs
/// a decided mark.
enum SubmissionProgress {
    /// The questions this paper is expected to answer, in rubric order. When
    /// an assignment has no rubric yet, its existing rows are all there is to
    /// go on.
    static func expectedRefs(for submission: Submission) -> [String] {
        let specs = submission.assignment?.questionSpecs ?? []
        if !specs.isEmpty {
            return specs
                .sorted { $0.sortOrder < $1.sortOrder }
                .map(\.questionRef)
        }
        return submission.results.map(\.questionRef)
    }

    static func isComplete(_ submission: Submission) -> Bool {
        isComplete(submission, refs: expectedRefs(for: submission))
    }

    private static func isComplete(_ submission: Submission, refs: [String]) -> Bool {
        guard !refs.isEmpty else { return false }
        let decided = Set(
            submission.results
                .filter(\.hasDecidedMark)
                .map(\.questionRef)
        )
        return refs.allSatisfy { decided.contains($0) }
    }

    static func totalFinalMark(for submission: Submission) -> Double {
        submission.results.filter(\.hasDecidedMark).map(\.finalMark).reduce(0, +)
    }

    /// Re-derives a paper's status from its data. Safe to call on every open:
    /// it only moves papers between "needs review" and "reviewed", never
    /// touching work that is queued, still marking, failed, or exported.
    @discardableResult
    static func reconcile(_ submission: Submission) -> Bool {
        reconcile(submission, rubricRefs: nil)
    }

    private static func reconcile(_ submission: Submission, rubricRefs: [String]?) -> Bool {
        let status = submission.status
        guard status == .needsReview || status == .reviewed else { return false }

        let refs = rubricRefs ?? expectedRefs(for: submission)
        if isComplete(submission, refs: refs) {
            let total = totalFinalMark(for: submission)
            let totalChanged = submission.totalFinalMark != total
            if totalChanged { submission.totalFinalMark = total }
            if status != .reviewed { submission.status = .reviewed }
            return totalChanged || status != .reviewed
        }

        guard status == .reviewed else { return false }
        // It was called reviewed on incomplete data. Put it back in the queue
        // so the missing questions get marked.
        submission.status = .needsReview
        return true
    }

    /// A question the model omitted used to leave no row at all, so it could
    /// never be marked and never blocked completion. Give it a zero-mark
    /// suggestion to check, anchored where the rubric prints it.
    @discardableResult
    static func backfillMissingResults(in submission: Submission) -> Int {
        let specs = submission.assignment?.questionSpecs.sorted { $0.sortOrder < $1.sortOrder } ?? []
        return backfillMissingResults(in: submission, specs: specs)
    }

    private static func backfillMissingResults(in submission: Submission, specs: [QuestionSpec]) -> Int {
        let status = submission.status
        // Only papers that have actually been through marking. A queued paper
        // gets its rows from the queue; filling them here would make it look
        // marked before the model has seen it.
        guard status == .needsReview || status == .reviewed else { return 0 }
        // A paper with no rows at all has no anchor to place the missing ones
        // against; padding it with rubric guesses would put marks on the wrong
        // answers. It belongs back in the marking queue, not in a repair pass.
        guard !specs.isEmpty, !submission.pages.isEmpty, !submission.results.isEmpty else { return 0 }

        let existing = Set(submission.results.map(\.questionRef))
        var added = 0
        for spec in specs where !existing.contains(spec.questionRef) {
            let result = QuestionResult(
                questionRef: spec.questionRef,
                questionSpecId: spec.id,
                pageIndex: spec.blankPageIndex,
                anchorX: spec.anchorX,
                anchorY: spec.anchorY,
                aiMark: 0,
                maxMark: spec.maxMark,
                aiFeedback: "No mark was returned for this question — check the answer.",
                confidence: .low,
                state: .suggested
            )
            result.submission = submission
            submission.results.append(result)
            added += 1
        }
        return added
    }

    /// Repairs legacy results and statuses before the assignment is reviewed.
    static func prepareForReview(_ assignment: Assignment) -> Bool {
        let specs = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
        let refs = specs.map(\.questionRef)
        var changed = false
        for submission in assignment.submissions
        where submission.status == .needsReview || submission.status == .reviewed {
            let added = backfillMissingResults(in: submission, specs: specs)
            // Without a rubric the paper's existing rows define completion.
            let repaired = reconcile(submission, rubricRefs: refs.isEmpty ? submission.results.map(\.questionRef) : refs)
            if added > 0 || repaired { changed = true }
        }
        return changed
    }

    /// Repairs every paper that has already been through marking. Papers the
    /// pipeline has not touched are left alone — their missing rows are the
    /// queue's job, not a repair pass's.
    @discardableResult
    static func backfillMissingResults(in assignment: Assignment) -> Int {
        var added = 0
        for submission in assignment.submissions
        where submission.status == .needsReview || submission.status == .reviewed {
            added += backfillMissingResults(in: submission)
        }
        return added
    }

    /// Reconciles a whole class. Returns true when anything changed.
    @discardableResult
    static func reconcile(_ assignment: Assignment) -> Bool {
        var changed = false
        for submission in assignment.submissions where reconcile(submission) {
            changed = true
        }
        return changed
    }
}

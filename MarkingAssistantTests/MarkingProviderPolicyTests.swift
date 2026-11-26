import XCTest
@testable import MarkingAssistant

/// The queue's behaviour when the provider pushes back. These numbers decide
/// whether a busy minute costs a retry or a class full of failed papers, so
/// they are pinned down rather than tuned by hand.
final class MarkingProviderPolicyTests: XCTestCase {
    // MARK: Retry classification

    func testRetriesRateLimitsAndServerErrors() {
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(status: 429))
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(status: 500))
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(status: 503))
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(status: 599))
    }

    func testDoesNotRetryErrorsThatWillNotChange() {
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(status: 400), "A rejected image stays rejected")
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(status: 401), "A bad key stays bad")
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(status: 402), "No credit doesn't refill")
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(status: 404))
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(status: 200))
    }

    func testRetriesDroppedConnectionsButNotCancellation() {
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(urlError: URLError(.timedOut)))
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(urlError: URLError(.notConnectedToInternet)))
        XCTAssertTrue(ProviderRetryPolicy.isRetryable(urlError: URLError(.networkConnectionLost)))
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(urlError: URLError(.cancelled)))
        XCTAssertFalse(ProviderRetryPolicy.isRetryable(urlError: NSError(domain: "x", code: 1)))
    }

    // MARK: Backoff

    func testBackoffDoublesAndCaps() {
        XCTAssertEqual(ProviderRetryPolicy.delay(forAttempt: 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(ProviderRetryPolicy.delay(forAttempt: 2), 1.0, accuracy: 0.0001)
        XCTAssertEqual(ProviderRetryPolicy.delay(forAttempt: 3), 2.0, accuracy: 0.0001)
        XCTAssertEqual(ProviderRetryPolicy.delay(forAttempt: 9), 8.0, accuracy: 0.0001)
        XCTAssertEqual(ProviderRetryPolicy.delay(forAttempt: 3, jitter: 0.3), 2.3, accuracy: 0.0001)
    }

    func testAttemptBudgetLeavesRoomsForBursts() {
        XCTAssertGreaterThan(ProviderRetryPolicy.maxAttempts, 1)
        XCTAssertLessThanOrEqual(ProviderRetryPolicy.maxAttempts, 6)
    }

    func testConcurrencyIsClamped() {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: "markingConcurrency") }

        defaults.removeObject(forKey: "markingConcurrency")
        XCTAssertEqual(MarkingConcurrency.limit, MarkingConcurrency.defaultValue)
        XCTAssertGreaterThan(MarkingConcurrency.limit, 2, "Two at a time is what made a class slow to mark")

        defaults.set(0, forKey: "markingConcurrency")
        XCTAssertEqual(MarkingConcurrency.limit, MarkingConcurrency.defaultValue)

        defaults.set(99, forKey: "markingConcurrency")
        XCTAssertEqual(MarkingConcurrency.limit, 8, "Never let a burst grow unbounded")

        defaults.set(-3, forKey: "markingConcurrency")
        XCTAssertEqual(MarkingConcurrency.limit, 1)
    }

    // MARK: Teacher-facing messages

    func testEachFailureSaysSomethingUseful() {
        XCTAssertTrue(
            MarkingFailure.describe(OpenAICompatibleProvider.ProviderError.http(status: 402, detail: ""))
                .localizedCaseInsensitiveContains("credit"),
            "Out of balance is a billing problem, not a settings one"
        )
        XCTAssertTrue(
            MarkingFailure.describe(OpenAICompatibleProvider.ProviderError.http(status: 429, detail: ""))
                .localizedCaseInsensitiveContains("busy")
        )
        XCTAssertTrue(
            MarkingFailure.describe(OpenAICompatibleProvider.ProviderError.http(status: 401, detail: ""))
                .localizedCaseInsensitiveContains("key")
        )
        XCTAssertTrue(
            MarkingFailure.describe(OpenAICompatibleProvider.ProviderError.imageRejected)
                .localizedCaseInsensitiveContains("image")
        )
        XCTAssertFalse(
            MarkingFailure.describe(OpenAICompatibleProvider.ProviderError.http(status: 402, detail: ""))
                .localizedCaseInsensitiveContains("Settings"),
            "The settings are fine when the account is out of credit"
        )
    }

    func testTransportFailureReadsAsAConnectionProblem() {
        let message = MarkingFailure.describe(URLError(.notConnectedToInternet))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("connection") ||
                      message.localizedCaseInsensitiveContains("reach"))
    }

    func testUnknownFailureFallsBackToSomethingActionable() {
        let message = MarkingFailure.describe(nil)
        XCTAssertFalse(message.isEmpty)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("try"))
    }

    /// The sidebar shows this in a narrow panel: one short line, never a
    /// paragraph, even when the model ignores the prompt.
    func testFeedbackIsOneShortLine() {
        XCTAssertEqual(
            MarkingFeedback.compact("Correct method; arithmetic slip in the last line."),
            "Correct method; arithmetic slip in the last line."
        )

        let paragraph = """
        The student correctly identified that the resultant force is zero and         stated Newton's first law. However, the calculation of acceleration \
        omitted the mass of the trolley, so the final answer of 4.5 m/s² is \
        wrong. Method mark awarded for the correct formula and substitution, \
        but the answer mark is not available.
        """
        let compact = MarkingFeedback.compact(paragraph)
        XCTAssertLessThanOrEqual(compact.count, 241, "A paragraph must be cut down")
        XCTAssertFalse(compact.contains("\n"), "No line breaks in the panel")

        let long = String(repeating: "word ", count: 80)
        XCTAssertLessThanOrEqual(MarkingFeedback.compact(long).count, 241)
    }

    /// Refresh puts failed papers back in the queue for one more pass. A paper
    /// the teacher has already decided is left alone: the decision outranks a
    /// retry, and re-marking would replace work they approved.
    @MainActor
    func testRefreshRequeuesFailedPapersButNeverDecidedWork() {
        let assignment = Assignment(title: "Test", maxTotal: 10, schemeStatus: .ready)

        let failed = Submission(
            studentName: "Ali",
            originalFilename: "Ali.pdf",
            localPdfRelativePath: "Papers/Ali.pdf",
            status: .failed
        )
        failed.errorMessage = "Provider busy"
        failed.assignment = assignment
        assignment.submissions.append(failed)

        let decided = Submission(
            studentName: "Bo",
            originalFilename: "Bo.pdf",
            localPdfRelativePath: "Papers/Bo.pdf",
            status: .failed
        )
        decided.assignment = assignment
        let confirmed = QuestionResult(
            questionRef: "1(a)",
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.5,
            anchorY: 0.5,
            aiMark: 1,
            maxMark: 2,
            aiFeedback: "",
            confidence: .high,
            state: .confirmed
        )
        confirmed.submission = decided
        decided.results.append(confirmed)
        assignment.submissions.append(decided)

        let reviewed = Submission(
            studentName: "Chai",
            originalFilename: "Chai.pdf",
            localPdfRelativePath: "Papers/Chai.pdf",
            status: .needsReview
        )
        reviewed.assignment = assignment
        assignment.submissions.append(reviewed)

        let retried = AssignmentImportPipeline.requeueFailed(in: assignment)

        XCTAssertEqual(retried, 1)
        XCTAssertEqual(failed.status, .queued)
        XCTAssertNil(failed.errorMessage, "A retry clears the old reason")
        XCTAssertEqual(decided.status, .failed, "An accepted mark outranks a retry")
        XCTAssertEqual(reviewed.status, .needsReview, "Only failures are retried")
    }

    /// The credential has to survive a relaunch and never be readable back as
    /// plain text in the UI.
    func testAPIKeyRoundTripsThroughTheKeychain() throws {
        let originalProvider = AIProviderSettings.activeProvider
        let original = AIKeyStore.key(for: .deepseek)
        defer {
            AIProviderSettings.activeProvider = originalProvider
            if let original { try? AIKeyStore.save(original, for: .deepseek) } else { AIKeyStore.clear(for: .deepseek) }
        }
        AIProviderSettings.activeProvider = .deepseek

        AIKeyStore.clear(for: .deepseek)
        XCTAssertNil(AIKeyStore.key)
        XCTAssertFalse(AIKeyStore.hasKey)
        XCTAssertFalse(AIProviderConfig.current().isConfigured)

        try AIKeyStore.save("  sk-test-0123456789abcdef  ", for: .deepseek)

        XCTAssertEqual(AIKeyStore.key, "sk-test-0123456789abcdef", "Pasted whitespace is not part of the key")
        XCTAssertTrue(AIKeyStore.hasKey)
        XCTAssertTrue(AIProviderConfig.current().isConfigured)
        XCTAssertEqual(AIKeyStore.maskedKey, "sk-…cdef")
        XCTAssertFalse(AIKeyStore.maskedKey?.contains("0123456789ab") == true, "Only the last four characters are shown")

        AIKeyStore.clear(for: .deepseek)
        XCTAssertNil(AIKeyStore.key)
    }

    /// A paste with the wrong shape is rejected at the point of entry instead
    /// of becoming a 401 in the middle of marking a class.
    func testAPIKeyRejectsValuesThatAreNotDeepSeekKeys() {
        let originalProvider = AIProviderSettings.activeProvider
        defer { AIProviderSettings.activeProvider = originalProvider }
        AIProviderSettings.activeProvider = .deepseek

        XCTAssertThrowsError(try AIKeyStore.save(""))
        XCTAssertThrowsError(try AIKeyStore.save("   "))
        XCTAssertThrowsError(try AIKeyStore.save("sk-short"))
        XCTAssertThrowsError(try AIKeyStore.save("ghp_notadeepseekkey_at_all"))
    }
}

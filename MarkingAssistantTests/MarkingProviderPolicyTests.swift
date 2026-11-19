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

    // MARK: Text-only fallback

    /// A 400 means "rejected", not "this model has no vision". Falling back to
    /// text-only is only honest while the prompt still describes the page —
    /// otherwise the model marks work it cannot see and answers anyway.
    func testOnlyPromptsThatStillCarryThePageRetryWithoutImages() {
        // Rubric extraction sends both documents' coordinate maps.
        let rubric = """
        BLANK QUESTION PAPER (images + OCR coordinate map):
        PAGE 0:
        [0.09,0.05] S.4 Physics — Homework 3

        MARKING SCHEME (images + OCR coordinate map):
        PAGE 0:
        [0.09,0.05] 1(a) 2 marks
        """
        // Region detection sends one page's map.
        let regions = """
        PAGE INDEX: 0
        QUESTION REFERENCES ON THIS PAGE: 1(a), 1(b)
        OCR COORDINATE MAP (may be incomplete):
        PAGE 0:
        [0.09,0.05] 1(a) State the equation
        """
        // Marking sends the page image only — this is the #6 prompt.
        let marking = """
        STUDENT: Chan Tai Man
        LAYOUT MODE: on_worksheet — students wrote answers on the worksheet itself.

        Mark every rubric question against the student's work.
        """

        XCTAssertTrue(
            OpenAICompatibleProvider.describesPagesInText(rubric),
            "Rubric extraction keeps its text-only fallback"
        )
        XCTAssertTrue(
            OpenAICompatibleProvider.describesPagesInText(regions),
            "Region detection keeps its text-only fallback"
        )
        XCTAssertFalse(
            OpenAICompatibleProvider.describesPagesInText(marking),
            "Marking must fail loudly: its images are its only account of the page"
        )
    }
}

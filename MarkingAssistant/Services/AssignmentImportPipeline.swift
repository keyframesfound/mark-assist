import CryptoKit
import Foundation
import SwiftData

/// Import diagnostics that survive a cable: a line per stage, per download and
/// per failure in `Documents/import.log`.
///
/// NSLog only reaches the unified system log, which needs a sysdiagnose to
/// read back. The file can be copied off the device while the app is running,
/// so a stall can be diagnosed without reproducing it under the debugger.
enum ImportLog {
    private static let buffer = ImportLogBuffer()

    /// Appends one line. Cheap enough for the main actor: the line goes into an
    /// in-memory buffer and a serial background queue does the file work, so a
    /// log write never opens, stats or seeks a handle on the caller's thread.
    static func write(_ message: String) {
        buffer.append(message)
    }
}

/// Drains `ImportLog` lines to `Documents/import.log` off the calling thread.
///
/// Opening, seeking and writing a `FileHandle` per line measured ~200 µs, and
/// the import pipeline writes several lines per student page from the main
/// actor. Writers now only take a lock long enough to append to a string; the
/// queue below flushes in batches of `maxBatch` lines or after
/// `flushInterval`, preserving write order.
private final class ImportLogBuffer: @unchecked Sendable {
    private static let maxBatch = 32
    private static let flushInterval: TimeInterval = 0.25
    private static let maxFileBytes = 500_000

    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()
    private let queue = DispatchQueue(label: "app.markassist.import-log", qos: .utility)
    private var pending = ""
    private var pendingLines = 0
    private var flushScheduled = false

    func append(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        print("MA-IMPORT \(line)", terminator: "")

        lock.lock()
        pending += line
        pendingLines += 1
        let batchFull = pendingLines >= Self.maxBatch
        let needsTimer = !batchFull && !flushScheduled
        if needsTimer { flushScheduled = true }
        lock.unlock()

        if batchFull {
            queue.async { self.drain() }
        } else if needsTimer {
            queue.asyncAfter(deadline: .now() + Self.flushInterval) { self.drain() }
        }
    }

    /// Takes everything buffered so far. Serial queue, so batches never
    /// interleave — the on-disk order is the append order.
    private func drain() {
        lock.lock()
        let chunk = pending
        pending = ""
        pendingLines = 0
        flushScheduled = false
        lock.unlock()
        guard !chunk.isEmpty else { return }
        write(chunk)
    }

    private func write(_ chunk: String) {
        guard let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else { return }
        let url = documents.appendingPathComponent("import.log")
        let data = Data(chunk.utf8)

        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int,
           size > Self.maxFileBytes {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            // First line, or the file was just rotated away.
            try? data.write(to: url)
        }
    }
}

/// What the import pipeline is doing right now, for one assignment.
///
/// The wizard starts the download and dismisses; the assignment screen is
/// where the teacher watches it. This is the one place both can see: a stage
/// and, while files are moving, a count that becomes a determinate bar.
@MainActor
final class AssignmentPipelineMonitor: ObservableObject {
    static let shared = AssignmentPipelineMonitor()

    struct Status: Equatable {
        var stage: String
        var done: Int = 0
        var total: Int = 0
        var isDeterminate: Bool { total > 0 }
        var fraction: Double {
            guard total > 0 else { return 0 }
            return min(max(Double(done) / Double(total), 0), 1)
        }
    }

    @Published private(set) var statuses: [UUID: Status] = [:]

    private init() {}

    func status(for assignmentID: UUID) -> Status? {
        statuses[assignmentID]
    }

    func set(stage: String, done: Int = 0, total: Int = 0, for assignmentID: UUID) {
        statuses[assignmentID] = Status(stage: stage, done: done, total: total)
    }

    func clear(_ assignmentID: UUID) {
        statuses[assignmentID] = nil
    }
}

enum PipelineDeadlineExceeded: Error, LocalizedError {
    case timedOut

    var errorDescription: String? {
        "The request took too long."
    }
}

/// Makes sure a deadline race resumes its continuation once, whichever of the
/// work and the timer gets there first.
private final class DeadlineGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

/// The Drive-first import pipeline (teacher's flow): link a work folder, pick
/// the marking scheme + blank version from Drive, then everything imports and
/// marking starts by itself — rubric extraction runs automatically with no
/// confirmation gate, and the queue continues until paused or drained.
@MainActor
enum AssignmentImportPipeline {
    /// What the wizard collected from Drive.
    struct Spec {
        let workFolderID: String
        let workFolderName: String
        let schemeFileID: String
        let blankFileID: String
    }

    /// Full pipeline after the wizard dismisses: masters → student papers →
    /// rubric → marking. Stage messages stream to `progress` for the UI.
    static func run(
        assignment: Assignment,
        spec: Spec,
        in context: ModelContext,
        progress: (@MainActor (String) -> Void)? = nil
    ) async {
        let report: (String) -> Void = { message in
            ImportLog.write("stage: \(message)")
            progress?(message)
            AssignmentPipelineMonitor.shared.set(stage: message, for: assignment.id)
        }
        let assignmentID = assignment.id
        defer { AssignmentPipelineMonitor.shared.clear(assignmentID) }
        assignment.lastPipelineError = nil

        report("Downloading the marking scheme…")
        do {
            let schemeData = try await GoogleDriveService.shared.downloadFile(id: spec.schemeFileID)
            assignment.schemeDriveFileId = spec.schemeFileID
            assignment.schemeDriveMd5 = md5(of: schemeData)
            _ = try await AssignmentDocumentLoader.importMasterDoc(data: schemeData, kind: .scheme, assignment: assignment)
        } catch {
            finish(error, on: assignment)
            return
        }

        report("Downloading the blank version…")
        do {
            let blankData = try await GoogleDriveService.shared.downloadFile(id: spec.blankFileID)
            assignment.blankPaperDriveFileId = spec.blankFileID
            assignment.blankPaperDriveMd5 = md5(of: blankData)
            _ = try await AssignmentDocumentLoader.importMasterDoc(data: blankData, kind: .blankPaper, assignment: assignment)
        } catch {
            finish(error, on: assignment)
            return
        }

        // The rubric does not need the student papers, so it starts the
        // moment both masters are in — while the class is still downloading.
        // Waiting for thirty PDFs before asking the model to read a five-page
        // scheme was minutes of the screen doing one thing at a time.
        let rubricTask = Task { @MainActor in
            await readRubric(assignment: assignment, in: context, reportsStatus: false)
        }

        do {
            report("Downloading from Google Drive…")
            assignment.driveSubmissionsFolderId = spec.workFolderID
            assignment.driveSubmissionsFolderName = spec.workFolderName
            _ = try await GoogleDriveService.shared.syncSubmissions(
                for: assignment,
                in: context,
                progress: { done, total in
                    AssignmentPipelineMonitor.shared.set(
                        stage: "Downloading from Google Drive…",
                        done: done,
                        total: total,
                        for: assignmentID
                    )
                }
            )
        } catch {
            _ = await rubricTask.value
            finish(error, on: assignment)
            return
        }

        let rubricReady = await rubricTask.value
        guard rubricReady else {
            progress?("The rubric needs a retry before marking can start.")
            return
        }
        await startMarkingWhenReady(assignment: assignment, in: context, progress: progress)
    }

    /// The always-automatic rubric step: normalise the scheme into question
    /// specs, mark the assignment `.ready` immediately (no confirmation gate —
    /// the rubric stays editable later from the assignment screen), and let
    /// the queue drain. Called by the initial pipeline and by Refresh.
    static func extractRubricAndStartMarking(
        assignment: Assignment,
        in context: ModelContext,
        progress: (@MainActor (String) -> Void)? = nil
    ) async {
        let ready = await readRubric(assignment: assignment, in: context)
        guard ready else { return }
        await startMarkingWhenReady(assignment: assignment, in: context, progress: progress)
    }

    /// Reads the scheme into question specs. Returns whether marking has a
    /// usable rubric afterwards.
    ///
    /// `reportsStatus` is off when the import is downloading at the same time:
    /// the progress bar belongs to the papers then, and the rubric's own
    /// `schemeStatus` already says "reading" on screen.
    @discardableResult
    static func readRubric(
        assignment: Assignment,
        in context: ModelContext,
        reportsStatus: Bool = true
    ) async -> Bool {
        guard let blankRelative = assignment.blankPaperRelativePath,
              let schemeRelative = assignment.schemeRelativePath else { return false }

        assignment.schemeStatus = .extracting
        if reportsStatus {
            AssignmentPipelineMonitor.shared.set(
                stage: "Reading the marking scheme…",
                for: assignment.id
            )
        }
        ImportLog.write("rubric start (signed in: \(AuthService.shared.isSignedIn))")
        do {
            let config = AIProviderConfig.current()
            if !MarkingProviderFactory.usesMockProvider {
                if let error = config.setupError { throw error }
                guard AIConsent.isGranted(for: config.connection, destination: config.destination)
                else { throw ProviderError.consentRequired }
            }
            let provider = MarkingProviderFactory.make(config: config)
            // Reading and base64-encoding up to 30 page images is real work;
            // on the main actor it starved the download progress and made the
            // screen look frozen while both stages were actually running.
            let blankPageCount = assignment.blankPaperPageCount
            let paperLanguage = assignment.paperLanguage
            let (blank, scheme) = await Task.detached(priority: .userInitiated) {
                (
                    MarkingPayload.pagePayloads(relativeDir: blankRelative, pageCount: blankPageCount),
                    MarkingPayload.pagePayloads(relativeDir: schemeRelative, pageCount: nil)
                )
            }.value
            ImportLog.write("rubric payload: \(blank.count) blank, \(scheme.count) scheme page(s)")
            // A scheme read is one request, but a slow link can leave it
            // waiting for many minutes. Past the deadline the screen has to
            // move: either on with the rubric it already has, or to a Retry.
            let extraction = try await withDeadline(seconds: Self.rubricDeadline) {
                try await provider.normaliseScheme(
                    blankPages: blank,
                    schemePages: scheme,
                    paperLanguage: paperLanguage
                )
            }

            ImportLog.write("rubric read: \(extraction.questions.count) question(s)")
            // The paper's full score is the sum of its questions, and the
            // extractor is the only thing that knows them — the teacher is no
            // longer asked for it before import. A total that was typed by
            // hand (it no longer matches the old rubric's sum) is kept.
            let previousTotal = assignment.questionSpecs.map(\.maxMark).reduce(0, +)
            let totalWasDerived = assignment.maxTotal <= 0
                || abs(assignment.maxTotal - previousTotal) < 0.001
            replaceSpecs(with: extraction, on: assignment, in: context)
            if totalWasDerived {
                assignment.maxTotal = assignment.questionSpecs.map(\.maxMark).reduce(0, +)
            }
            let clarification = SchemeClarificationSession.sanitized(
                from: extraction.clarificationQuestions
            )
            assignment.schemeClarification = clarification
            assignment.schemeStatus = (clarification?.isPending == true) ? .needsConfirmation : .ready
            assignment.lastPipelineError = nil
            MAHaptic.fire(.success)
            if reportsStatus { AssignmentPipelineMonitor.shared.clear(assignment.id) }
            return true
        } catch {
            ImportLog.write("rubric failed: \(error)")
            if reportsStatus { AssignmentPipelineMonitor.shared.clear(assignment.id) }
            // A rubric the teacher already accepted is still a rubric. Losing
            // the scheme read must not block marking when there is one.
            if !assignment.questionSpecs.isEmpty {
                assignment.schemeStatus = .ready
                assignment.lastPipelineError = "Couldn't re-read the marking scheme. Keeping the \(assignment.questionSpecs.count) questions you had."
                return true
            }
            assignment.schemeStatus = .draft
            assignment.lastPipelineError = Self.rubricFailureMessage(for: error)
            MAHaptic.fire(.error)
            return false
        }
    }

    /// Starts the queue once the rubric is in — but not before the teacher has
    /// drawn the areas question-by-question mode marks by.
    static func startMarkingWhenReady(
        assignment: Assignment,
        in context: ModelContext,
        progress: (@MainActor (String) -> Void)? = nil
    ) async {
        if assignment.hasPendingSchemeQuestions {
            progress?("Answer the AI's marking scheme questions to start marking.")
            return
        }
        guard assignment.schemeStatus == .ready else { return }
        if assignment.markingMode == .perQuestion, !assignment.hasCompleteCropLayout {
            progress?("Draw the question areas to start marking.")
            return
        }
        progress?("Marking student work…")
        await MarkingQueueActor.shared.processQueued(assignment: assignment, in: context)
    }

    /// How long the scheme read may run before the screen moves on.
    private static let rubricDeadline: Double = 150

    private static func rubricFailureMessage(for error: Error) -> String {
        if case PipelineDeadlineExceeded.timedOut = error {
            return "Reading the marking scheme took too long. Tap Retry — or add a blank paper and scheme again."
        }
        if let urlError = error as? URLError,
           urlError.code == .timedOut || urlError.code == .cannotConnectToHost {
            return "The AI provider didn't respond — it may be down. Tap Retry when it's back."
        }
        return "Couldn't read the marking scheme: \(error.localizedDescription)"
    }

    /// Runs `operation`, giving up after `seconds`. A network call with no
    /// deadline is what left the assignment stuck on "Reading the marking
    /// scheme…" with nothing to tap.
    static func withDeadline<T>(
        seconds: Double,
        _ operation: @escaping () async throws -> T
    ) async throws -> T {
        // A task group waits for every child before it returns, so a provider
        // request that ignored cancellation could hold the screen long past
        // the deadline. This race resumes exactly once and returns at the
        // deadline whatever the request is still doing.
        let gate = DeadlineGate()
        let work = Task { try await operation() }
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard gate.claim() else { return }
                work.cancel()
                ImportLog.write("deadline hit after \(Int(seconds))s")
                continuation.resume(throwing: PipelineDeadlineExceeded.timedOut)
            }
            Task {
                do {
                    let value = try await work.value
                    guard gate.claim() else { return }
                    timer.cancel()
                    continuation.resume(returning: value)
                } catch {
                    guard gate.claim() else { return }
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Refresh button: re-check the master documents (re-import if their
    /// Drive checksum changed), delta-sync the student work folder, and
    /// resume whatever pipeline work is still outstanding.
    static func refresh(
        assignment: Assignment,
        in context: ModelContext,
        progress: (@MainActor (Int, Int) -> Void)? = nil
    ) async throws -> (summary: GoogleDriveService.SyncSummary, retried: Int) {
        let assignmentID = assignment.id
        defer { AssignmentPipelineMonitor.shared.clear(assignmentID) }
        AssignmentPipelineMonitor.shared.set(
            stage: "Checking Google Drive…",
            for: assignmentID
        )
        assignment.lastPipelineError = nil

        // Master documents may have been edited on Drive since import. They
        // are checked by id, wherever they live — neither has to sit inside
        // the work folder for an edit to be noticed.
        if let schemeID = assignment.schemeDriveFileId,
           let file = try? await GoogleDriveService.shared.file(id: schemeID),
           file.md5Checksum != assignment.schemeDriveMd5 {
            let data = try await GoogleDriveService.shared.downloadFile(id: schemeID)
            _ = try await AssignmentDocumentLoader.importMasterDoc(data: data, kind: .scheme, assignment: assignment)
            assignment.schemeDriveMd5 = file.md5Checksum
            assignment.schemeStatus = .draft // re-extract below
        }
        if let blankID = assignment.blankPaperDriveFileId,
           let file = try? await GoogleDriveService.shared.file(id: blankID),
           file.md5Checksum != assignment.blankPaperDriveMd5 {
            let data = try await GoogleDriveService.shared.downloadFile(id: blankID)
            _ = try await AssignmentDocumentLoader.importMasterDoc(data: data, kind: .blankPaper, assignment: assignment)
            assignment.blankPaperDriveMd5 = file.md5Checksum
            assignment.schemeStatus = .draft
        }

        let summary = try await GoogleDriveService.shared.syncSubmissions(
            for: assignment,
            in: context,
            progress: { done, total in
                AssignmentPipelineMonitor.shared.set(
                    stage: "Downloading from Google Drive…",
                    done: done,
                    total: total,
                    for: assignmentID
                )
                progress?(done, total)
            }
        )

        // One more pass at papers that failed to mark. A failure is often
        // transient — the provider was busy, the PDF had not finished
        // downloading, or its page images were not on disk yet — and refresh
        // is exactly when the teacher expects another try. The re-queue is
        // before the branch below so both a fresh rubric and an existing one
        // pick the papers up.
        let retried = requeueFailed(in: assignment)
        if retried > 0 {
            try? context.save()
        }

        // Resume the pipeline if it never completed, or start marking any
        // freshly synced papers.
        if assignment.schemeStatus == .draft,
           assignment.blankPaperRelativePath != nil,
           assignment.schemeRelativePath != nil {
            await extractRubricAndStartMarking(assignment: assignment, in: context)
        } else if assignment.schemeStatus == .ready {
            await MarkingQueueActor.shared.processQueued(assignment: assignment, in: context)
        }
        AssignmentPipelineMonitor.shared.clear(assignmentID)
        return (summary, retried)
    }

    /// Puts failed papers back in the queue for one more marking pass.
    ///
    /// Anything the teacher has decided is left alone: a paper holding a
    /// confirmed or rejected mark went wrong *after* a decision and must not
    /// be re-marked over the top of it. Suggested rows do not count — those
    /// are exactly what a retry is meant to replace.
    @discardableResult
    static func requeueFailed(in assignment: Assignment) -> Int {
        var retried = 0
        for submission in assignment.submissions where submission.status == .failed {
            guard !submission.results.contains(where: { $0.state != .suggested }) else { continue }
            submission.status = .queued
            submission.errorMessage = nil
            retried += 1
        }
        return retried
    }

    private static func replaceSpecs(
        with extraction: SchemeExtraction,
        on assignment: Assignment,
        in context: ModelContext
    ) {
        for spec in assignment.questionSpecs {
            context.delete(spec)
        }
        assignment.questionSpecs = []
        // The model can echo a paper's "(C)" as "©", and iOS can turn a typed
        // one into it too. Refs are identifiers, so they are stored canonical.
        let refs = QuestionRef.uniqueRefsCasePreserving(for: extraction.questions.map(\.questionRef))
        for (index, question) in extraction.questions.enumerated() {
            // The marker compares a letter, so the stored key is the letter the
            // scheme names and nothing else: 「答案：C」 and 「B — 因為…」 both
            // become "C"/"B", and a written answer becomes "". The kind is the
            // extractor's own, defaulting to `auto` when it said nothing.
            // A short-answer row is never compared as a letter. Storing a key
            // the extractor volunteered anyway would become authoritative the
            // moment the teacher switched that row back to auto.
            let answerKey = question.questionKind == .shortAnswer
                ? ""
                : MultipleChoiceMarker.letter(in: question.answerKey ?? "")
                    .map { String($0) } ?? ""
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: refs[index],
                blankPageIndex: question.blankPageIndex,
                anchorX: question.anchorX,
                anchorY: question.anchorY,
                questionText: question.questionText,
                markingCriteria: question.markingCriteria,
                modelAnswer: question.modelAnswer,
                maxMark: question.maxMark,
                questionKind: question.questionKind,
                answerKey: answerKey
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
    }

    private static func finish(_ error: Error, on assignment: Assignment) {
        ImportLog.write("failed: \(error)")
        assignment.lastPipelineError = error.localizedDescription
        MAHaptic.fire(.error)
    }

    private static func md5(of data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

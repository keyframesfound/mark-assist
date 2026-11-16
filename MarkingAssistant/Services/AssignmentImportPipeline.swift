import CryptoKit
import Foundation
import SwiftData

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
        let report: (String) -> Void = { message in progress?(message) }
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

        do {
            report("Importing student work…")
            assignment.driveSubmissionsFolderId = spec.workFolderID
            assignment.driveSubmissionsFolderName = spec.workFolderName
            _ = try await GoogleDriveService.shared.syncSubmissions(for: assignment, in: context)
        } catch {
            finish(error, on: assignment)
            return
        }

        await extractRubricAndStartMarking(assignment: assignment, in: context, progress: progress)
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
        guard let blankRelative = assignment.blankPaperRelativePath,
              let schemeRelative = assignment.schemeRelativePath else { return }

        assignment.schemeStatus = .extracting
        progress?("Reading the marking scheme…")
        do {
            let provider = MarkingProviderFactory.make()
            let blank = MarkingPayload.pagePayloads(relativeDir: blankRelative, pageCount: assignment.blankPaperPageCount)
            let scheme = MarkingPayload.pagePayloads(relativeDir: schemeRelative, pageCount: nil)
            let extraction = try await provider.normaliseScheme(blankPages: blank, schemePages: scheme)

            replaceSpecs(with: extraction, on: assignment, in: context)
            assignment.schemeStatus = .ready
            MAHaptic.fire(.success)

            progress?("Marking student work…")
            await MarkingQueueActor.shared.processQueued(assignment: assignment, in: context)
        } catch {
            assignment.schemeStatus = .draft
            finish(error, on: assignment)
        }
    }

    /// Refresh button: re-check the master documents (re-import if their
    /// Drive checksum changed), delta-sync the student work folder, and
    /// resume whatever pipeline work is still outstanding.
    static func refresh(
        assignment: Assignment,
        in context: ModelContext
    ) async throws -> GoogleDriveService.SyncSummary {
        assignment.lastPipelineError = nil

        // Master documents may have been edited on Drive since import.
        if let folderID = assignment.driveSubmissionsFolderId {
            let files = try await GoogleDriveService.shared.listChildren(of: folderID, mimeType: "application/pdf")
            for file in files {
                if file.id == assignment.schemeDriveFileId, file.md5Checksum != assignment.schemeDriveMd5 {
                    let data = try await GoogleDriveService.shared.downloadFile(id: file.id)
                    _ = try await AssignmentDocumentLoader.importMasterDoc(data: data, kind: .scheme, assignment: assignment)
                    assignment.schemeDriveMd5 = file.md5Checksum
                    assignment.schemeStatus = .draft // re-extract below
                }
                if file.id == assignment.blankPaperDriveFileId, file.md5Checksum != assignment.blankPaperDriveMd5 {
                    let data = try await GoogleDriveService.shared.downloadFile(id: file.id)
                    _ = try await AssignmentDocumentLoader.importMasterDoc(data: data, kind: .blankPaper, assignment: assignment)
                    assignment.blankPaperDriveMd5 = file.md5Checksum
                    assignment.schemeStatus = .draft
                }
            }
        }

        let summary = try await GoogleDriveService.shared.syncSubmissions(for: assignment, in: context)

        // Resume the pipeline if it never completed, or start marking any
        // freshly synced papers.
        if assignment.schemeStatus == .draft,
           assignment.blankPaperRelativePath != nil,
           assignment.schemeRelativePath != nil {
            await extractRubricAndStartMarking(assignment: assignment, in: context)
        } else if assignment.schemeStatus == .ready {
            await MarkingQueueActor.shared.processQueued(assignment: assignment, in: context)
        }
        return summary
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
        for (index, question) in extraction.questions.enumerated() {
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: question.questionRef,
                blankPageIndex: question.blankPageIndex,
                anchorX: question.anchorX,
                anchorY: question.anchorY,
                questionText: question.questionText,
                markingCriteria: question.markingCriteria,
                modelAnswer: question.modelAnswer,
                maxMark: question.maxMark
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
    }

    private static func finish(_ error: Error, on assignment: Assignment) {
        assignment.lastPipelineError = error.localizedDescription
        MAHaptic.fire(.error)
    }

    private static func md5(of data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

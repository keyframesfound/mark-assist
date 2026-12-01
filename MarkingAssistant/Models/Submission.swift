import Foundation
import SwiftData

enum SubmissionStatus: String, Codable, CaseIterable {
    case queued
    case marking
    case needsReview = "needs_review"
    case reviewed
    case exported
    case failed
}

@Model
final class Submission {
    var id: UUID
    /// Derived from the file name stem: "Chan Tai Man.pdf" → "Chan Tai Man".
    var studentName: String
    var originalFilename: String
    var driveFileId: String?
    var driveMd5Checksum: String?
    var driveModifiedTime: Date?
    /// Drive file id of this student's flattened marked PDF in `Marked/` —
    /// re-exports replace that file instead of piling up duplicates.
    var driveMarkedFileId: String?
    /// SHA-256 of the PDF bytes last uploaded for this paper. A render with the
    /// same hash is the file Drive already has, so the sync skips the upload.
    /// Additive and optional: existing stores migrate lightly with it nil.
    var lastUploadedPDFHash: String?
    var localPdfRelativePath: String
    var statusRaw: String
    var errorMessage: String?
    var totalAIMark: Double
    var totalFinalMark: Double
    /// The sum of the decided marks as they stand.
    ///
    /// `totalFinalMark` is a cache written when a paper is called reviewed, so
    /// during marking it still holds the value from import — zero on a fresh
    /// paper, which is why the total on the sheet read 0 while the boxes held
    /// real marks. Anything that draws or exports the paper's own score reads
    /// this instead.
    var liveTotal: Double {
        results.filter(\.hasDecidedMark).map(\.finalMark).reduce(0, +)
    }
    var overallComment: String
    var lastOpenedPageIndex: Int

    var assignment: Assignment?

    @Relationship(deleteRule: .cascade, inverse: \SubmissionPage.submission)
    var pages: [SubmissionPage] = []

    @Relationship(deleteRule: .cascade, inverse: \QuestionResult.submission)
    var results: [QuestionResult] = []

    @Relationship(deleteRule: .cascade, inverse: \BookmarkRect.submission)
    var bookmarks: [BookmarkRect] = []

    var status: SubmissionStatus {
        get { SubmissionStatus(rawValue: statusRaw) ?? .queued }
        set { statusRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        studentName: String,
        originalFilename: String,
        localPdfRelativePath: String,
        status: SubmissionStatus = .queued
    ) {
        self.id = id
        self.studentName = studentName
        self.originalFilename = originalFilename
        self.localPdfRelativePath = localPdfRelativePath
        self.statusRaw = status.rawValue
        self.totalAIMark = 0
        self.totalFinalMark = 0
        self.overallComment = ""
        self.lastOpenedPageIndex = 0
        self.driveMarkedFileId = nil
    }
}

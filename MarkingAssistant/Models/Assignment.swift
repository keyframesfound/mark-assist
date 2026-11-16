import Foundation
import SwiftData

/// Whether students write answers on the worksheet itself or on separate answer sheets.
enum LayoutMode: String, Codable, CaseIterable {
    case onWorksheet = "on_worksheet"
    case separateSheets = "separate_sheets"
}

/// Lifecycle of the marking-scheme normalisation job.
enum SchemeStatus: String, Codable, CaseIterable {
    case draft
    case extracting
    case needsConfirmation = "needs_confirmation"
    case ready
}

@Model
final class Assignment {
    var id: UUID
    var title: String
    var maxTotal: Double
    var layoutModeRaw: String
    var schemeStatusRaw: String

    // Master documents (relative paths inside Documents/, never binary blobs).
    var blankPaperRelativePath: String?
    var blankPaperDriveFileId: String?
    var blankPaperDriveMd5: String?
    var blankPaperPageCount: Int
    var schemeRelativePath: String?
    var schemeDriveFileId: String?
    var schemeDriveMd5: String?

    // Google Drive binding.
    var driveSubmissionsFolderId: String?
    var driveSubmissionsFolderName: String?
    var driveMarkedFolderId: String?
    var lastSyncedAt: Date?

    var profile: MarkingProfile?
    var classFolder: ClassFolder?

    @Relationship(deleteRule: .cascade, inverse: \QuestionSpec.assignment)
    var questionSpecs: [QuestionSpec] = []

    @Relationship(deleteRule: .cascade, inverse: \Submission.assignment)
    var submissions: [Submission] = []

    var createdAt: Date = Date()

    /// Starred in the library (Goodnotes favourites).
    var isFavorite: Bool = false

    /// Last failure of the auto import/rubric pipeline, surfaced on the
    /// assignment screen until the next successful run clears it.
    var lastPipelineError: String?

    var layoutMode: LayoutMode {
        get { LayoutMode(rawValue: layoutModeRaw) ?? .onWorksheet }
        set { layoutModeRaw = newValue.rawValue }
    }

    var schemeStatus: SchemeStatus {
        get { SchemeStatus(rawValue: schemeStatusRaw) ?? .draft }
        set { schemeStatusRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        title: String,
        maxTotal: Double,
        layoutMode: LayoutMode = .onWorksheet,
        schemeStatus: SchemeStatus = .draft
    ) {
        self.id = id
        self.title = title
        self.maxTotal = maxTotal
        self.layoutModeRaw = layoutMode.rawValue
        self.schemeStatusRaw = schemeStatus.rawValue
        self.blankPaperPageCount = 0
        self.createdAt = Date()
    }
}

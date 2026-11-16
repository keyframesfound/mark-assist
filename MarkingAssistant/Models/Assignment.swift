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

/// How the review canvas walks the class.
enum MarkingMode: String, Codable, CaseIterable, Identifiable {
    /// One paper at a time — Previous/Next Student, every question on it.
    case perStudent = "per_student"
    /// One question at a time — Previous/Next Question, every student's page
    /// for that question stacked on one screen.
    case perQuestion = "per_question"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .perStudent: "Whole paper"
        case .perQuestion: "Question by question"
        }
    }

    var subtitle: String {
        switch self {
        case .perStudent: "Mark one student's entire paper, then the next student."
        case .perQuestion: "Mark one question across the whole class, then the next question."
        }
    }

    var symbol: String {
        switch self {
        case .perStudent: "doc.on.doc"
        case .perQuestion: "list.number"
        }
    }
}

@Model
final class Assignment {
    var id: UUID
    var title: String
    var maxTotal: Double
    var layoutModeRaw: String
    var schemeStatusRaw: String
    /// How the review canvas walks the class (`whole paper` vs `per question`).
    var markingModeRaw: String = MarkingMode.perStudent.rawValue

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

    var markingMode: MarkingMode {
        get { MarkingMode(rawValue: markingModeRaw) ?? .perStudent }
        set { markingModeRaw = newValue.rawValue }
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
        self.markingModeRaw = MarkingMode.perStudent.rawValue
        self.blankPaperPageCount = 0
        self.createdAt = Date()
    }
}

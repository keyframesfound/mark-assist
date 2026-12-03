import Foundation
import SwiftData

/// How the AI should choose the language of per-question feedback.
enum FeedbackLanguage: String, Codable, CaseIterable, Identifiable {
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"
    case matchStudent = "match_student"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .english: "English"
        case .traditionalChinese: "Traditional Chinese"
        case .simplifiedChinese: "Simplified Chinese"
        case .matchStudent: "Match Student's Language"
        }
    }
}

/// One uploaded reference PDF (past marking scheme, examiner report, …).
struct ProfileReferenceFile: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var relativePath: String
    var addedAt: Date
}

/// A reusable marking instruction set written in Markdown by the teacher.
@Model
final class MarkingProfile {
    var id: UUID
    var name: String
    var contentMarkdown: String
    var feedbackLanguageRaw: String
    var updatedAt: Date

    /// Markdown guide distilled from the uploaded reference PDFs — past
    /// marking schemes (e.g. HKDSE) that should shape how the AI marks.
    var referenceGuidance: String = ""
    var referenceGuidanceUpdatedAt: Date?
    /// JSON-encoded `[ProfileReferenceFile]`.
    var referenceFilesJSON: String = "[]"

    /// Decode cache for `referenceFiles`, keyed on the exact JSON string.
    @Transient private var cachedReferenceFiles: [ProfileReferenceFile]?
    @Transient private var cachedReferenceFilesSource: String?

    /// Assignments that currently use this profile. Deleting a profile leaves them without one.
    @Relationship(deleteRule: .nullify, inverse: \Assignment.profile)
    var assignments: [Assignment] = []

    var feedbackLanguage: FeedbackLanguage {
        get { FeedbackLanguage(rawValue: feedbackLanguageRaw) ?? .english }
        set { feedbackLanguageRaw = newValue.rawValue }
    }

    var referenceFiles: [ProfileReferenceFile] {
        get {
            if let cached = cachedReferenceFiles, cachedReferenceFilesSource == referenceFilesJSON {
                return cached
            }
            let decoded = (try? JSONDecoder().decode(
                [ProfileReferenceFile].self,
                from: Data(referenceFilesJSON.utf8)
            )) ?? []
            cachedReferenceFiles = decoded
            cachedReferenceFilesSource = referenceFilesJSON
            return decoded
        }
        set {
            referenceFilesJSON = (try? JSONEncoder().encode(newValue))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
    }

    init(
        id: UUID = UUID(),
        name: String,
        contentMarkdown: String = "",
        feedbackLanguage: FeedbackLanguage = .english,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.contentMarkdown = contentMarkdown
        self.feedbackLanguageRaw = feedbackLanguage.rawValue
        self.updatedAt = updatedAt
    }
}

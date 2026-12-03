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

/// One page-slice of a teacher-drawn crop, in page fractions (0…1).
struct CropSegment: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var pageIndex: Int
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    /// The vertical band the marking canvas understands. The horizontal part
    /// travels with the crop separately because ink still lives on the whole
    /// page.
    var band: CropBand {
        CropBand(top: min(y, y + height), bottom: max(y, y + height))
    }

    var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// A teacher-drawn question area on the blank paper.
///
/// One crop can own several rubric rows (1(b)(i), (ii), (iii)) and can be
/// split over a page break: each page slice is a segment, and a card stitches
/// them back together in order.
struct QuestionCrop: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    /// Rubric rows this area answers. Chosen from a list, never typed.
    var questionRefs: [String] = []
    /// One slice per page, consecutive pages.
    var segments: [CropSegment] = []
    var sortOrder: Int = 0

    /// What the rail calls it: a single ref, or the shared prefix of several.
    var label: String {
        let refs = questionRefs.sorted()
        guard let first = refs.first else { return "Crop" }
        // The rail never shows a symbol a ref may have been stored with.
        guard refs.count > 1 else { return QuestionRef.display(first) }
        // "1(b)(i)", "1(b)(ii)" → "1(b)"
        if let open = first.lastIndex(of: "("), open != first.startIndex {
            let prefix = String(first[..<open])
            if refs.allSatisfy({ $0.hasPrefix(prefix + "(") }) {
                return QuestionRef.display(prefix)
            }
        }
        return QuestionRef.display(first)
    }

    var orderedSegments: [CropSegment] {
        segments.sorted { $0.pageIndex < $1.pageIndex }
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

    /// The language the paper is printed in. Drives the OCR scripts, the
    /// prompt's reading rules and (by default) the feedback language.
    /// "en" is the default so every assignment made before this existed keeps
    /// its exact behaviour.
    var paperLanguageRaw: String = "en"

    /// Overrides the marking profile's feedback language for this paper alone.
    /// Nil means "follow the profile", and with no profile the paper's own
    /// language is used — so a Chinese paper is not commented on in English
    /// merely because the teacher forgot a second setting.
    var feedbackLanguageOverrideRaw: String?

    // Master documents (relative paths inside Documents/, never binary blobs).
    var blankPaperRelativePath: String?
    var blankPaperDriveFileId: String?
    var blankPaperDriveMd5: String?
    var blankPaperPageCount: Int
    var schemeRelativePath: String?
    var schemeDriveFileId: String?
    var schemeDriveMd5: String?

    // Google Drive binding. The work folder and the marked-papers folder are
    // settings; the scheme and blank paper are picked as files, from anywhere
    // in Drive, so they need no folder of their own.
    var driveSubmissionsFolderId: String?
    var driveSubmissionsFolderName: String?
    /// Cached id of the `Marked/` folder inside the work folder. Export
    /// resolves it by listing the work folder, so a stale id repairs itself.
    var driveMarkedFolderId: String?
    var lastSyncedAt: Date?

    // The paper's own total field, resolved from the blank version's OCR at
    // import. Page-normalized; nil when the paper prints no such field, in
    // which case the total goes to the top-right whitespace.
    var totalFieldX: Double?
    var totalFieldY: Double?
    var totalFieldWidth: Double?
    var totalFieldHeight: Double?

    var profile: MarkingProfile?
    var classFolder: ClassFolder?

    @Relationship(deleteRule: .cascade, inverse: \QuestionSpec.assignment)
    var questionSpecs: [QuestionSpec] = []

    @Relationship(deleteRule: .cascade, inverse: \Submission.assignment)
    var submissions: [Submission] = []

    var createdAt: Date = Date()

    /// Starred in the library (Goodnotes favourites).
    var isFavorite: Bool = false

    /// Whether the AI's comment is drawn beside each answer on the paper.
    /// Persisted per assignment, so a teacher who marks without comments does
    /// not have them back on the next paper.
    var showsMarkLabels: Bool = true

    /// Whether the answer areas are outlined. Separate from the comments on
    /// purpose: a teacher checking the marks themselves hides the comments and
    /// keeps the boxes, or the other way round.
    var showsAnswerAreas: Bool = true

    /// Retired in 1.2 with the Lost/Full filter. Both verdicts always draw.
    var showsLostMarkRegions: Bool = true

    /// Retired in 1.2 with the Lost/Full filter. Both verdicts always draw.
    var showsFullMarkRegions: Bool = true

    /// Last failure of the auto import/rubric pipeline, surfaced on the
    /// assignment screen until the next successful run clears it.
    var lastPipelineError: String?

    /// Teacher-drawn question areas, JSON-encoded. Nil means "not set up",
    /// which is what question-by-question mode blocks on.
    var cropLayoutData: Data?

    /// Shared score-box positions and groups, keyed by page index.
    var scoreBoxLayoutData: Data?

    /// AI clarifying questions and locked teacher answers from the marking-scheme review.
    var schemeClarificationData: Data?

    var schemeClarification: SchemeClarificationSession? {
        get {
            guard let schemeClarificationData else { return nil }
            return try? JSONDecoder().decode(
                SchemeClarificationSession.self, from: schemeClarificationData
            )
        }
        set {
            schemeClarificationData = newValue.flatMap { try? JSONEncoder().encode($0) }
        }
    }

    var hasPendingSchemeQuestions: Bool {
        schemeClarification?.isPending == true
    }

    var scoreBoxLayouts: [Int: ScoreBoxCustomization] {
        get {
            guard let scoreBoxLayoutData else { return [:] }
            return (try? JSONDecoder().decode(
                [Int: ScoreBoxCustomization].self, from: scoreBoxLayoutData
            )) ?? [:]
        }
        set {
            scoreBoxLayoutData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue)
        }
    }

    /// Decode cache for `crops`, keyed on the exact bytes in
    /// `cropLayoutData`. Every writer goes through that stored property, so a
    /// byte compare is enough to know when the cache is stale.
    @Transient private var cachedCrops: [QuestionCrop]?
    @Transient private var cachedCropsSource: Data?

    var layoutMode: LayoutMode {
        get { LayoutMode(rawValue: layoutModeRaw) ?? .onWorksheet }
        set { layoutModeRaw = newValue.rawValue }
    }

    /// Where the total belongs on the page, or nil when the paper has no
    /// printed field to write it in.
    var totalFieldRect: CGRect? {
        get {
            guard let x = totalFieldX, let y = totalFieldY,
                  let width = totalFieldWidth, let height = totalFieldHeight,
                  width > 0, height > 0
            else { return nil }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        set {
            totalFieldX = newValue.map { $0.origin.x }
            totalFieldY = newValue.map { $0.origin.y }
            totalFieldWidth = newValue.map { $0.size.width }
            totalFieldHeight = newValue.map { $0.size.height }
        }
    }

    var schemeStatus: SchemeStatus {
        get { SchemeStatus(rawValue: schemeStatusRaw) ?? .draft }
        set { schemeStatusRaw = newValue.rawValue }
    }

    var markingMode: MarkingMode {
        get { MarkingMode(rawValue: markingModeRaw) ?? .perStudent }
        set { markingModeRaw = newValue.rawValue }
    }

    var paperLanguage: PaperLanguage {
        get { PaperLanguage(rawValue: paperLanguageRaw) ?? .english }
        set { paperLanguageRaw = newValue.rawValue }
    }

    var feedbackLanguageOverride: FeedbackLanguage? {
        get { feedbackLanguageOverrideRaw.flatMap(FeedbackLanguage.init(rawValue:)) }
        set { feedbackLanguageOverrideRaw = newValue?.rawValue }
    }

    /// What the marker writes per-question feedback in: the paper's own
    /// override first, then the profile's setting, then the paper's language.
    var effectiveFeedbackLanguage: FeedbackLanguage {
        feedbackLanguageOverride
            ?? profile?.feedbackLanguage
            ?? paperLanguage.defaultFeedbackLanguage
    }

    // MARK: Question crops

    var crops: [QuestionCrop] {
        get {
            if let cached = cachedCrops, cachedCropsSource == cropLayoutData {
                return cached
            }
            guard let data = cropLayoutData,
                  let decoded = try? JSONDecoder().decode([QuestionCrop].self, from: data)
            else {
                cachedCrops = []
                cachedCropsSource = cropLayoutData
                return []
            }
            let sorted = decoded.sorted {
                let lhs = $0.orderedSegments.first
                let rhs = $1.orderedSegments.first
                if (lhs?.pageIndex ?? 0) != (rhs?.pageIndex ?? 0) {
                    return (lhs?.pageIndex ?? 0) < (rhs?.pageIndex ?? 0)
                }
                if (lhs?.y ?? 0) != (rhs?.y ?? 0) {
                    return (lhs?.y ?? 0) < (rhs?.y ?? 0)
                }
                return $0.sortOrder < $1.sortOrder
            }
            cachedCrops = sorted
            cachedCropsSource = data
            return sorted
        }
        set {
            cropLayoutData = try? JSONEncoder().encode(newValue)
        }
    }

    /// The rubric row's drawn area, if the teacher gave it one.
    func crop(for questionRef: String) -> QuestionCrop? {
        crops.first { $0.questionRefs.contains(questionRef) }
    }

    /// The rows a crop answers, in the rubric's order rather than alphabetical
    /// order — 1(a), 1(b)(i), 1(b)(ii), not 1(a), 1(b)(i), 1(b)(ii) by string.
    func orderedRefs(for crop: QuestionCrop) -> [String] {
        let order = Dictionary(
            uniqueKeysWithValues: questionSpecs.map { ($0.questionRef, $0.sortOrder) }
        )
        return crop.questionRefs.sorted {
            (order[$0] ?? Int.max) < (order[$1] ?? Int.max)
        }
    }

    /// True when question-by-question marking is framed by the teacher's own
    /// areas — the feed then marks a crop at a time instead of a row at a time.
    var usesCropFeed: Bool {
        markingMode == .perQuestion && hasCompleteCropLayout
    }

    /// Rows no crop owns yet. Question-by-question marking waits for this to
    /// be empty.
    var uncoveredQuestionRefs: [String] {
        let allCrops = crops
        let covered = Set(allCrops.flatMap(\.questionRefs))
        return questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
            .filter { !covered.contains($0) }
    }

    /// True when every rubric row belongs to exactly one crop and every crop
    /// has at least one page slice.
    var hasCompleteCropLayout: Bool {
        let allCrops = crops
        guard !questionSpecs.isEmpty, !allCrops.isEmpty else { return false }
        guard allCrops.allSatisfy({ !$0.segments.isEmpty && !$0.questionRefs.isEmpty }) else {
            return false
        }
        let refs = allCrops.flatMap(\.questionRefs)
        let all = Set(questionSpecs.map(\.questionRef))
        return refs.count == all.count && Set(refs) == all
    }

    init(
        id: UUID = UUID(),
        title: String,
        maxTotal: Double,
        layoutMode: LayoutMode = .onWorksheet,
        schemeStatus: SchemeStatus = .draft,
        paperLanguage: PaperLanguage = .english
    ) {
        self.id = id
        self.title = title
        self.maxTotal = maxTotal
        self.layoutModeRaw = layoutMode.rawValue
        self.schemeStatusRaw = schemeStatus.rawValue
        self.markingModeRaw = MarkingMode.perStudent.rawValue
        self.paperLanguageRaw = paperLanguage.rawValue
        self.blankPaperPageCount = 0
        self.createdAt = Date()
    }
}

import Foundation
import SwiftData
import UIKit

/// The no-account sample library App Review walks through.
///
/// Every screen it opens is local: while the flag is on, Drive and the marking
/// provider both resolve to their mocks, so the demo is complete with the
/// network switched off. It writes its own classes and remembers their UUIDs,
/// so leaving removes exactly what it made and nothing else.
enum DemoMode {
    /// Shared with the views, which observe it through `@AppStorage`.
    static let sessionKey = "demo.session"
    /// Comma-joined UUIDs of the class folders the demo created.
    static let folderIDsKey = "demo.folderIDs"

    static var isActive: Bool {
        UserDefaults.standard.bool(forKey: sessionKey)
    }

    /// Turns the demo on and seeds it. Idempotent: the seed returns early once
    /// classes exist, so a second tap keeps the one sample library.
    @MainActor
    static func start(in container: ModelContainer) {
        UserDefaults.standard.set(true, forKey: sessionKey)
        // Drive availability is gated on being signed in; the demo is signed
        // in with no token, so no screen asks a reviewer for a school account.
        AuthService.shared.enterDemo()
        DemoData.seedIfNeeded(container)
        // Rasterising and OCR'ing the sample papers takes seconds; it runs
        // behind the shelf, exactly as it does on the launch path.
        Task { @MainActor in
            await DemoData.loadSampleDocsIfNeeded(container)
        }
    }

    /// Deletes the demo's classes — identified by the UUIDs it recorded, never
    /// by name — then clears the flags. A real library is left alone.
    @MainActor
    static func exit(in context: ModelContext) {
        let ids = recordedFolderIDs
        if !ids.isEmpty {
            let folders = (try? context.fetch(FetchDescriptor<ClassFolder>()))?
                .filter { ids.contains($0.id) } ?? []
            for folder in folders {
                for assignment in folder.assignments {
                    FileStorageManager.shared.removeAssignment(assignment.id)
                    context.delete(assignment)
                }
                context.delete(folder)
            }
            try? context.save()
        }
        UserDefaults.standard.removeObject(forKey: folderIDsKey)
        UserDefaults.standard.removeObject(forKey: sessionKey)
    }

    /// Called by the seeder with the folders it just inserted. Merged, so a
    /// later seed pass cannot drop earlier IDs.
    @MainActor
    static func recordCreatedFolders(_ folders: [ClassFolder]) {
        let merged = recordedFolderIDs.union(folders.map(\.id))
        let value = merged.map(\.uuidString).sorted().joined(separator: ",")
        UserDefaults.standard.set(value, forKey: folderIDsKey)
    }

    private static var recordedFolderIDs: Set<UUID> {
        let raw = UserDefaults.standard.string(forKey: folderIDsKey) ?? ""
        return Set(raw.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }
}

/// Seeds realistic sample data when launched with `-seedDemoData`, or while
/// `DemoMode` is on — used for simulator testing before the Drive/PDF
/// pipeline is wired up.
enum DemoData {
    @MainActor
    static func seedIfNeeded(_ container: ModelContainer) {
        if ProcessInfo.processInfo.arguments.contains("-seedQuiz2C") {
            Task { @MainActor in await seedQuiz2C(in: container.mainContext) }
            return
        }
        // TEMP-UNITE: screenshot hook, reverted after the run.
        if ProcessInfo.processInfo.arguments.contains("-importUnitE") {
            Task { @MainActor in await importUnitE(in: container.mainContext) }
            return
        }
        // The shipped demo is the same content, reachable without a launch
        // argument: App Review has no school account to sign in with.
        guard DemoMode.isActive
            || ProcessInfo.processInfo.arguments.contains("-seedDemoData")
        else { return }
        let context = container.mainContext

        let folderFetch = FetchDescriptor<ClassFolder>()
        if let existing = try? context.fetch(folderFetch), !existing.isEmpty { return }

        let physics = ClassFolder(name: "S.4 Physics (A)", colorHex: "0288D1", sortOrder: 0)
        let maths = ClassFolder(name: "S.2 Mathematics (C)", colorHex: "2E7D32", sortOrder: 1)
        context.insert(physics)
        context.insert(maths)
        // Remember what the demo owns, so leaving removes its own classes and
        // never a teacher's lookalike.
        if DemoMode.isActive {
            DemoMode.recordCreatedFolders([physics, maths])
        }

        let newton = Assignment(title: "HW 3 — Newton's Laws", maxTotal: 35)
        newton.classFolder = physics
        newton.schemeStatus = .ready
        newton.isFavorite = true
        // Demo/testing: open this paper question-by-question so the
        // whole-class stack can be exercised without the Drive wizard.
        if ProcessInfo.processInfo.arguments.contains("-questionModeDemo") {
            newton.markingMode = .perQuestion
        }
        physics.assignments.append(newton)

        let kinematics = Assignment(title: "HW 1 — Kinematics Basics", maxTotal: 20)
        kinematics.classFolder = physics
        kinematics.schemeStatus = .draft
        physics.assignments.append(kinematics)

        let algebra = Assignment(title: "WS 5 — Quadratic Equations", maxTotal: 28)
        algebra.classFolder = maths
        algebra.schemeStatus = .draft
        maths.assignments.append(algebra)

        let physicsProfile = MarkingProfile(
            name: "Physics — Working Marks First",
            contentMarkdown: "## Marking approach\n- Award method marks even when the final numeric answer slips.\n- Show ECF clearly: carry the error forward, don't double-penalise.\n- Keep written feedback to one actionable sentence per part.",
            feedbackLanguage: .english
        )
        let mathsProfile = MarkingProfile(
            name: "Maths — Step Checking",
            contentMarkdown: "## Marking approach\n- Check each algebraic step; a wrong step with a correct answer still loses the method mark.\n- Praise neat working explicitly once per script.",
            feedbackLanguage: .matchStudent
        )
        context.insert(physicsProfile)
        context.insert(mathsProfile)
        newton.profile = physicsProfile
        kinematics.profile = physicsProfile
        algebra.profile = mathsProfile

        let names = [
            "Chan Tai Man", "Wong Siu Ling", "Lee Ka Ho", "Cheung Wing Yan",
            "Lam Chi Kit", "Ng Hoi Ching", "Ho Tsz Kwan", "Yip Chun Hei",
        ]
        let statuses: [SubmissionStatus] = [
            .reviewed, .needsReview, .needsReview, .queued,
            .queued, .reviewed, .queued, .failed,
        ]
        for (index, name) in names.enumerated() {
            let submission = Submission(
                studentName: name,
                originalFilename: "\(name).pdf",
                localPdfRelativePath: "Assignments/demo/\(name).pdf",
                status: statuses[index]
            )
            submission.assignment = newton
            newton.submissions.append(submission)
            if statuses[index] == .reviewed || statuses[index] == .exported {
                submission.totalFinalMark = [28, 31.5, 24, 33][index % 4]
                submission.totalAIMark = submission.totalFinalMark
            }
            if statuses[index] == .failed {
                // This paper never arrived, so the reason has to be about
                // fetching it — not about recognising pages it doesn't have.
                submission.errorMessage = "Couldn't download this paper from Drive."
            }
        }

        seedResults(
            into: newton,
            for: "Chan Tai Man",
            state: .confirmed,
            marks: [2, 2, 1, 3, 1, 2, 3, 3, 2, 2, 3, 4],
            page1Extras: true
        )
        seedResults(
            into: newton,
            for: "Wong Siu Ling",
            state: .suggested,
            marks: [2, 1, 1, 2, 1, 2, 0, 3],
            feedbackVariants: true
        )
        seedResults(
            into: newton,
            for: "Lee Ka Ho",
            state: .suggested,
            marks: [2, 2, 1, 3, 0, 1, 3, 2],
            feedbackVariants: true
        )

        seedBookmarks(into: newton)
        seedSpecs(into: newton)
        if newton.markingMode == .perQuestion {
            if ProcessInfo.processInfo.arguments.contains("-cropSetupDemo") {
                // Open the crop editor instead of the feed: for exercising the
                // setup screen in the simulator.
                newton.cropLayoutData = nil
            } else {
                seedCrops(into: newton)
            }
        }
    }

    /// Question specs matching the seeded sample paper, so "Review Rubric"
    /// and the AI payload have real content in demo runs.
    private static func seedSpecs(into assignment: Assignment) {
        guard assignment.questionSpecs.isEmpty else { return }
        // Blank-paper anchors per question — page splits match the sample
        // paper (1(a)–2(a) on page 1, the rest on page 2).
        let specs: [(ref: String, page: Int, y: Double, max: Double)] = [
            ("1(a)", 0, 0.119, 2), ("1(b)", 0, 0.185, 2), ("1(c)", 0, 0.216, 1),
            ("2(a)", 0, 0.244, 3), ("2(b)", 1, 0.097, 1), ("3(a)", 1, 0.125, 2),
            ("3(b)", 1, 0.151, 3), ("4", 1, 0.358, 3),
        ]
        for (index, item) in specs.enumerated() {
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: item.ref,
                blankPageIndex: item.page,
                anchorX: 0.14,
                anchorY: item.y,
                questionText: "Question \(item.ref)",
                markingCriteria: "1M for correct method, 1A for correct value with unit.",
                modelAnswer: "",
                maxMark: item.max
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
    }

    /// Seeds the real Quiz 2C fixture: the blank paper, the marking scheme and
    /// all 30 marked scripts, copied into the app's Documents by
    /// `Scripts/seed-quiz2c.sh`. Used with `-seedQuiz2C`.
    @MainActor
    private static func seedQuiz2C(in context: ModelContext) async {
        let folderFetch = FetchDescriptor<ClassFolder>()
        if let existing = try? context.fetch(folderFetch),
           existing.contains(where: { $0.name == "Quiz 2C" }) {
            return
        }

        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Quiz2C", isDirectory: true)
        let studentsDir = base.appendingPathComponent("students", isDirectory: true)
        guard FileManager.default.fileExists(atPath: base.appendingPathComponent("blank.pdf").path),
              FileManager.default.fileExists(atPath: base.appendingPathComponent("marking-scheme.pdf").path)
        else { return }

        let folder = ClassFolder(name: "Quiz 2C", colorHex: "6A4C93", sortOrder: 0)
        context.insert(folder)

        let assignment = Assignment(title: "Science Quiz 2C", maxTotal: 30)
        assignment.classFolder = folder
        folder.assignments.append(assignment)
        context.insert(assignment)
        assignment.markingMode = .perQuestion
        assignment.schemeStatus = .ready

        if let blank = try? Data(contentsOf: base.appendingPathComponent("blank.pdf")) {
            _ = try? await AssignmentDocumentLoader.importMasterDoc(
                data: blank, kind: .blankPaper, assignment: assignment
            )
        }
        if let scheme = try? Data(contentsOf: base.appendingPathComponent("marking-scheme.pdf")) {
            _ = try? await AssignmentDocumentLoader.importMasterDoc(
                data: scheme, kind: .scheme, assignment: assignment
            )
        }

        seedQuiz2CSpecs(into: assignment)
        if !ProcessInfo.processInfo.arguments.contains("-cropSetupDemo") {
            seedQuiz2CCrops(into: assignment)
        }

        let files = (try? FileManager.default.contentsOfDirectory(
            at: studentsDir,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in files.filter({ $0.pathExtension.lowercased() == "pdf" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: url) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let submission = Submission(
                studentName: name,
                originalFilename: url.lastPathComponent,
                localPdfRelativePath: "",
                status: .queued
            )
            submission.assignment = assignment
            assignment.submissions.append(submission)
            context.insert(submission)

            let directory = FileStorageManager.shared.assignmentDirectory(assignment.id)
                .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let pdfURL = directory.appendingPathComponent("original.pdf")
            try? data.write(to: pdfURL, options: .atomic)
            submission.localPdfRelativePath = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"

            let pageCount = PDFProcessingService.shared.pageCount(of: pdfURL)
            for index in 0..<pageCount {
                guard let image = PDFProcessingService.shared.rasterizePage(
                    of: pdfURL,
                    index: index,
                    longEdge: PDFProcessingService.storedLongEdge
                ) else { continue }
                let relative = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/page_\(index).jpg"
                try? PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
                let page = SubmissionPage(
                    pageIndex: index,
                    imageRelativePath: relative,
                    width: Double(image.size.width),
                    height: Double(image.size.height)
                )
                page.submission = submission
                submission.pages.append(page)
            }

            // One AI suggestion per rubric row, so the feed has marks, score
            // boxes and ghost numbers to lay out. Deterministic: alternate
            // full marks and zero by row so screenshots stay comparable.
            let ordered = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
            for (index, spec) in ordered.enumerated() {
                guard spec.blankPageIndex < pageCount else { continue }
                let aiMark: Double = index % 2 == 0 ? spec.maxMark : 0
                let result = QuestionResult(
                    questionRef: spec.questionRef,
                    questionSpecId: spec.id,
                    pageIndex: spec.blankPageIndex,
                    anchorX: 0.66,
                    anchorY: spec.anchorY,
                    aiMark: aiMark,
                    maxMark: spec.maxMark,
                    aiFeedback: "Seeded for the Quiz 2C fixture.",
                    confidence: .medium,
                    state: .suggested,
                    finalMark: aiMark
                )
                result.submission = submission
                submission.results.append(result)
            }
        }

        try? context.save()
    }

    private static func seedQuiz2CSpecs(into assignment: Assignment) {
        let specs: [(ref: String, page: Int, y: Double, max: Double)] = [
            ("A1", 0, 0.155, 1), ("A2", 0, 0.225, 1), ("A3", 0, 0.295, 1),
            ("B1", 0, 0.46, 1), ("B2", 0, 0.56, 1), ("B3", 0, 0.66, 1), ("B4", 1, 0.13, 1),
            ("C1(a)", 1, 0.26, 1), ("C1(b)", 1, 0.34, 1), ("C2(c)", 1, 0.42, 1),
            ("C3(d)", 1, 0.50, 1), ("C3(e)", 1, 0.58, 1),
            ("D1(a)", 2, 0.12, 1),
            ("D1(b)(i)", 2, 0.22, 1), ("D1(b)(ii)", 2, 0.34, 2), ("D1(b)(iii)", 2, 0.46, 1),
            ("D1(c)(i)", 2, 0.58, 2), ("D1(c)(ii)", 2, 0.70, 3),
            ("D2(a)", 3, 0.14, 2), ("D2(b)", 3, 0.28, 2), ("D2(c)", 3, 0.42, 2), ("D2(d)", 3, 0.56, 2),
        ]
        for (index, item) in specs.enumerated() {
            let spec = QuestionSpec(
                sortOrder: index,
                questionRef: item.ref,
                blankPageIndex: item.page,
                anchorX: 0.14,
                anchorY: item.y,
                questionText: "Question \(item.ref)",
                markingCriteria: "Award per the scheme.",
                modelAnswer: "",
                maxMark: item.max
            )
            spec.assignment = assignment
            assignment.questionSpecs.append(spec)
        }
    }

    /// Quiz 2C's areas as a teacher would draw them: three questions to a
    /// block, one rectangle per block. The feed then marks a whole block —
    /// 1(b)(i), (ii) and (iii) decided on the same picture.
    private static func seedQuiz2CCrops(into assignment: Assignment) {
        let specs = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
        var crops: [QuestionCrop] = []
        var pending: [QuestionSpec] = []

        func flush() {
            guard let first = pending.first, let last = pending.last else { return }
            let top = max(first.anchorY - 0.075, 0.01)
            let bottom = min(last.anchorY + 0.15, 0.99)
            crops.append(QuestionCrop(
                questionRefs: pending.map(\.questionRef),
                segments: [CropSegment(
                    pageIndex: first.blankPageIndex,
                    x: 0.06,
                    y: top,
                    width: 0.88,
                    height: max(bottom - top, 0.12)
                )],
                sortOrder: crops.count
            ))
            pending.removeAll()
        }

        for spec in specs {
            if let page = pending.first?.blankPageIndex, page != spec.blankPageIndex {
                flush()
            }
            pending.append(spec)
            if pending.count == 3 { flush() }
        }
        flush()
        assignment.crops = crops
    }

    /// One drawn area per demo question, so question-by-question mode has a
    /// complete layout without anyone drawing it first.
    private static func seedCrops(into assignment: Assignment) {
        let specs = assignment.questionSpecs.sorted { $0.sortOrder < $1.sortOrder }
        var crops: [QuestionCrop] = []
        for (index, spec) in specs.enumerated() {
            // Same readable height as a framed band, question in the middle.
            let top = max(spec.anchorY - 0.06, 0.01)
            let bottom = min(top + 0.19, 0.99)
            crops.append(QuestionCrop(
                questionRefs: [spec.questionRef],
                segments: [CropSegment(
                    pageIndex: spec.blankPageIndex,
                    x: 0.10,
                    y: top,
                    width: 0.80,
                    height: max(bottom - top, 0.10)
                )],
                sortOrder: index
            ))
        }
        assignment.crops = crops
    }

    /// Review-back rectangles over seeded answers, so the assignment screen's
    /// bookmark list and the canvas overlay have content in demo runs.
    private static func seedBookmarks(into assignment: Assignment) {
        let seeds: [(student: String, pageIndex: Int, rect: CGRect, note: String)] = [
            ("Chan Tai Man", 0, CGRect(x: 0.08, y: 0.27, width: 0.7, height: 0.09), "Good wrong answer"),
            ("Chan Tai Man", 1, CGRect(x: 0.08, y: 0.44, width: 0.6, height: 0.1), "Model answer"),
            ("Wong Siu Ling", 0, CGRect(x: 0.08, y: 0.57, width: 0.65, height: 0.1), "Whole class struggled here"),
        ]
        for seed in seeds {
            guard let submission = assignment.submissions.first(where: { $0.studentName == seed.student }) else { continue }
            let bookmark = BookmarkRect(
                pageIndex: seed.pageIndex,
                originX: seed.rect.origin.x,
                originY: seed.rect.origin.y,
                width: seed.rect.width,
                height: seed.rect.height,
                note: seed.note
            )
            bookmark.submission = submission
            submission.bookmarks.append(bookmark)
        }
    }

    /// Sample QuestionResults anchored to the sample question paper layout,
    /// so the marking canvas has content before the AI pipeline runs.
    // MARK: - Unit E screenshot import (temporary)

    /// TEMP-UNITE: builds a paper from PDFs in Documents/UnitE.
    @MainActor
    private static func importUnitE(in context: ModelContext) async {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UnitE", isDirectory: true)
        let blankURL = base.appendingPathComponent("blank.pdf")
        let schemeURL = base.appendingPathComponent("scheme.pdf")
        let studentURL = base.appendingPathComponent("student.pdf")
        guard FileManager.default.fileExists(atPath: blankURL.path),
              FileManager.default.fileExists(atPath: schemeURL.path),
              FileManager.default.fileExists(atPath: studentURL.path)
        else { return }

        let folder = ClassFolder(name: "Unit E", colorHex: "6A4C93", sortOrder: 0)
        context.insert(folder)
        let assignment = Assignment(title: "Unit E — Digital Learning", maxTotal: 45)
        assignment.classFolder = folder
        assignment.schemeStatus = .draft
        folder.assignments.append(assignment)
        context.insert(assignment)

        _ = try? await AssignmentDocumentLoader.importMasterDoc(from: blankURL, kind: .blankPaper, assignment: assignment)
        _ = try? await AssignmentDocumentLoader.importMasterDoc(from: schemeURL, kind: .scheme, assignment: assignment)

        let submission = Submission(
            studentName: "Vicky Wong",
            originalFilename: "student.pdf",
            localPdfRelativePath: "",
            status: .queued
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)
        context.insert(submission)

        let directory = FileStorageManager.shared.assignmentDirectory(assignment.id)
            .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("original.pdf")
        try? FileManager.default.copyItem(at: studentURL, to: destination)
        submission.localPdfRelativePath = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"

        let images = (try? PDFProcessingService.shared.rasterizePages(of: destination)) ?? []
        for (index, image) in images.enumerated() {
            let relative = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/page_\(index).jpg"
            try? PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
            let page = SubmissionPage(
                pageIndex: index,
                imageRelativePath: relative,
                width: Double(image.size.width),
                height: Double(image.size.height)
            )
            page.submission = submission
            submission.pages.append(page)
        }
        let ocr = (try? await LocalOCRService.shared.recognizePages(images)) ?? []
        try? LocalOCRService.shared.save(ocr, directory: directory)
        try? context.save()
    }

    /// The answer areas the sample paper's marks already imply.
    ///
    /// A seeded paper has no vision pass behind it, so without this the review
    /// canvas has nothing to outline and the demo looks unfinished: score boxes
    /// in the margin, no green or red around the answer itself. The box is
    /// built from the mark's own anchor — the spot beside the end of the
    /// writing — so it frames the handwriting rather than the question text.
    @MainActor
    private static func seedRegions(into assignment: Assignment, submission: Submission) async {
        let refs = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)
        guard !refs.isEmpty else { return }
        let signature = QuestionRegionSet.signature(for: refs)
        let byPage = Dictionary(grouping: submission.results, by: \.pageIndex)

        for page in submission.pages {
            let results = byPage[page.pageIndex] ?? []
            let regions: [QuestionRegion] = refs.compactMap { ref in
                guard let result = results.first(where: { $0.questionRef == ref }) else { return nil }
                let left = 0.115
                let right = min(max(result.anchorX + 0.02, left + 0.08), 0.97)
                let top = max(result.anchorY - 0.032, 0.02)
                let box = NormalizedBox(
                    x: left,
                    y: top,
                    w: right - left,
                    h: min(0.062, 0.98 - top)
                )
                return QuestionRegion(questionRef: ref, questionBox: box, answerBox: box)
            }
            guard !regions.isEmpty else { continue }
            await PageRegionStore.shared.seed(
                pageID: page.id,
                pageIndex: page.pageIndex,
                imageRelativePath: page.imageRelativePath,
                set: QuestionRegionSet(
                    version: QuestionRegionSet.currentVersion,
                    pageIndex: page.pageIndex,
                    refsSignature: signature,
                    regions: regions
                )
            )
        }
    }

    private static func seedResults(
        into assignment: Assignment,
        for studentName: String,
        state: QuestionResultState,
        marks: [Double],
        page1Extras: Bool = false,
        feedbackVariants: Bool = false
    ) {
        guard let submission = assignment.submissions.first(where: { $0.studentName == studentName }) else { return }

        // Anchors measured on the sample student paper: just past the right
        // edge of each handwritten answer, level with it. That is the same
        // spot the OCR-grounded placement computes, so a demo mark reads as
        // the teacher's tick beside the working — never on top of the answer
        // and never under the question text.
        let questions: [(page: Int, ref: String, x: Double, y: Double, max: Double)] = [
            (0, "1(a)", 0.280, 0.207, 2), (0, "1(b)", 0.447, 0.287, 2),
            (0, "1(c)", 0.383, 0.368, 1), (0, "2(a)", 0.534, 0.469, 3),
            (1, "2(b)", 0.469, 0.146, 1), (1, "3(a)", 0.379, 0.227, 2),
            (1, "3(b)", 0.674, 0.326, 3), (1, "4", 0.798, 0.426, 3),
        ]
        // The scheme's 5(a)–5(d) extended response has no printed section on
        // the sample paper — park the extras in the empty lower half of page 2.
        let page1Questions: [(page: Int, ref: String, x: Double, y: Double, max: Double)] = [
            (1, "5(a)", 0.52, 0.54, 2), (1, "5(b)", 0.52, 0.61, 2),
            (1, "5(c)", 0.52, 0.68, 3), (1, "5(d)", 0.52, 0.76, 4),
        ]

        let feedbacks: [String] = [
            "Correct F = ma stated; full marks.",
            "Method mark awarded; arithmetic slip in the final line.",
            "Correct approach, units missing.",
            "Answer blank — no working shown.",
        ]
        let confidences: [MarkingConfidence] = [.high, .medium, .high, .low]

        var all: [(page: Int, ref: String, x: Double, y: Double, max: Double)] = questions
        if page1Extras { all += page1Questions }

        let marksNeeded = all.count
        var marksSource = marks
        while marksSource.count < marksNeeded {
            marksSource.append(marksSource[marksSource.count % max(marks.count, 1)])
        }

        for (index, item) in all.enumerated() {
            let awarded = min(marksSource[index], item.max)
            let feedback = feedbacks[index % feedbacks.count]
            let result = QuestionResult(
                questionRef: item.ref,
                questionSpecId: nil,
                pageIndex: item.page,
                anchorX: item.x,
                anchorY: item.y,
                aiMark: awarded,
                maxMark: item.max,
                aiFeedback: feedback,
                confidence: confidences[index % confidences.count],
                state: state,
                finalMark: state == .suggested ? 0 : awarded,
                teacherFeedback: state == .suggested ? "" : feedback
            )
            if state == .rejected { result.markedByHand = true }
            result.submission = submission
            submission.results.append(result)
        }
        if state != .suggested {
            submission.totalAIMark = submission.results.map(\.finalMark).reduce(0, +)
            submission.totalFinalMark = submission.totalAIMark
        }
    }

    /// Loads the bundled sample PDFs through the real import pipeline:
    /// master docs onto the first assignment, plus one student submission.
    @MainActor
    static func loadSampleDocsIfNeeded(_ container: ModelContainer) async {
        guard DemoMode.isActive
            || ProcessInfo.processInfo.arguments.contains("-loadSampleDocs")
        else { return }
        let context = container.mainContext

        let assignmentFetch = FetchDescriptor<Assignment>(
            predicate: #Predicate { $0.title == "HW 3 — Newton's Laws" }
        )
        guard let assignment = try? context.fetch(assignmentFetch).first else { return }

        let bundle = Bundle.main
        guard let blankURL = bundle.url(forResource: "SampleBlankPaper", withExtension: "pdf"),
              let schemeURL = bundle.url(forResource: "SampleMarkingScheme", withExtension: "pdf"),
              let studentURL = bundle.url(forResource: "Chan Tai Man", withExtension: "pdf")
        else { return }

        _ = try? await AssignmentDocumentLoader.importMasterDoc(from: blankURL, kind: .blankPaper, assignment: assignment)
        _ = try? await AssignmentDocumentLoader.importMasterDoc(from: schemeURL, kind: .scheme, assignment: assignment)

        // Student submissions: the bundled filled paper stands in for each
        // student who should have rendered pages. Rasterise everything first
        // (pages appear immediately), then OCR.
        let skipOCR = ProcessInfo.processInfo.arguments.contains("-skipDemoOCR")
        let candidates = assignment.submissions.filter {
            $0.pages.isEmpty && ($0.status == .queued || $0.status == .needsReview || $0.status == .reviewed || $0.status == .exported)
        }

        var rasterized: [(submission: Submission, images: [UIImage], directory: URL)] = []
        for submission in candidates {
            let submissionDir = FileStorageManager.shared.assignmentDirectory(assignment.id)
                .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: submissionDir, withIntermediateDirectories: true)
            let destination = submissionDir.appendingPathComponent("original.pdf")
            try? FileManager.default.copyItem(at: studentURL, to: destination)
            submission.localPdfRelativePath = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"

            let images = (try? PDFProcessingService.shared.rasterizePages(of: destination)) ?? []
            for (index, image) in images.enumerated() {
                let relative = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/page_\(index).jpg"
                try? PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
                let page = SubmissionPage(
                    pageIndex: index,
                    imageRelativePath: relative,
                    width: Double(image.size.width),
                    height: Double(image.size.height)
                )
                page.submission = submission
                submission.pages.append(page)
            }
            rasterized.append((submission, images, submissionDir))
            await seedRegions(into: assignment, submission: submission)
        }

        if !skipOCR {
            for item in rasterized {
                let ocrResults = (try? await LocalOCRService.shared.recognizePages(item.images)) ?? []
                try? LocalOCRService.shared.save(ocrResults, directory: item.directory)
            }
        }

        // The maths assignment runs the full AI pipeline in mock tests:
        // master docs + one queued student, still in draft.
        let mathsFetch = FetchDescriptor<Assignment>(
            predicate: #Predicate { $0.title == "WS 5 — Quadratic Equations" }
        )
        if let maths = try? context.fetch(mathsFetch).first,
           maths.blankPaperRelativePath == nil,
           let blankURL = bundle.url(forResource: "SampleBlankPaper", withExtension: "pdf"),
           let schemeURL = bundle.url(forResource: "SampleMarkingScheme", withExtension: "pdf"),
           let studentURL = bundle.url(forResource: "Chan Tai Man", withExtension: "pdf")
        {
            _ = try? await AssignmentDocumentLoader.importMasterDoc(from: blankURL, kind: .blankPaper, assignment: maths)
            _ = try? await AssignmentDocumentLoader.importMasterDoc(from: schemeURL, kind: .scheme, assignment: maths)

            let submission = Submission(
                studentName: "Cheung Wing Yan",
                originalFilename: "Cheung Wing Yan.pdf",
                localPdfRelativePath: "",
                status: .queued
            )
            submission.assignment = maths
            maths.submissions.append(submission)

            let submissionDir = FileStorageManager.shared.assignmentDirectory(maths.id)
                .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: submissionDir, withIntermediateDirectories: true)
            let destination = submissionDir.appendingPathComponent("original.pdf")
            try? FileManager.default.copyItem(at: studentURL, to: destination)
            submission.localPdfRelativePath = "Assignments/\(maths.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"

            let images = (try? PDFProcessingService.shared.rasterizePages(of: destination)) ?? []
            for (index, image) in images.enumerated() {
                let relative = "Assignments/\(maths.id.uuidString)/submissions/\(submission.id.uuidString)/page_\(index).jpg"
                try? PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
                let page = SubmissionPage(
                    pageIndex: index,
                    imageRelativePath: relative,
                    width: Double(image.size.width),
                    height: Double(image.size.height)
                )
                page.submission = submission
                submission.pages.append(page)
            }
            let ocrResults = (try? await LocalOCRService.shared.recognizePages(images)) ?? []
            try? LocalOCRService.shared.save(ocrResults, directory: submissionDir)
        }

        // Exercise the export pipeline when asked (verifies CSV/ZIP/PDF rendering).
        if ProcessInfo.processInfo.arguments.contains("-exportAfterLoad") {
            let physicsFetch = FetchDescriptor<Assignment>(
                predicate: #Predicate { $0.title == "HW 3 — Newton's Laws" }
            )
            if let newton = try? context.fetch(physicsFetch).first {
                if let result = try? await ExportService.exportAll(for: newton) {
                    NSLog("EXPORT-OK csv=%@ zip=%@ pdfs=%d", result.csvURL.path, result.zipURL.path, result.pdfCount)
                }
            }
        }
    }
}

// MARK: - Sample paper (shipping path)

/// A sample paper a new teacher can import without a Google account.
///
/// The launch-argument seeders above exist for tests and vanish from a
/// shipping build; this is the same content wired to a button. It builds one
/// class, one assignment, the blank paper and marking scheme, and one student
/// — rasterised and OCR'd — so every screen the tutorial describes has
/// something real in it. Idempotent: calling it twice re-uses the class.
extension DemoData {
    static let sampleFolderName = "Sample class"
    /// The throwaway class belongs to the tutorial, so it is identified by the
    /// UUID we wrote when we made it — never by its display name. A teacher is
    /// free to have a class called "Sample class"; a launch-time purge keyed on
    /// that string would delete their term's work.
    static let sampleFolderDefaultsKey = "tutorialSampleFolderID"

    private static func storedSample(in context: ModelContext) -> ClassFolder? {
        guard let raw = UserDefaults.standard.string(forKey: sampleFolderDefaultsKey),
              let id = UUID(uuidString: raw) else { return nil }
        let fetch = FetchDescriptor<ClassFolder>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(fetch).first
    }

    /// Deletes the tutorial's own class, if it is still around. Safe to call on
    /// every launch: a clean finish removes it, and this catches the run that
    /// was force-quit on page two.
    @MainActor
    static func discardSamplePaper(in context: ModelContext) {
        guard let folder = storedSample(in: context) else {
            UserDefaults.standard.removeObject(forKey: sampleFolderDefaultsKey)
            return
        }
        for assignment in folder.assignments {
            FileStorageManager.shared.removeAssignment(assignment.id)
            context.delete(assignment)
        }
        context.delete(folder)
        try? context.save()
        UserDefaults.standard.removeObject(forKey: sampleFolderDefaultsKey)
    }

    @MainActor
    static func makeSamplePaper(
        in context: ModelContext,
        performOCR: Bool = true
    ) async -> ClassFolder? {
        // Reuse only the exact class we made last time, never a lookalike.
        if let existing = storedSample(in: context) { return existing }

        let bundle = Bundle.main
        guard let blankURL = bundle.url(forResource: "SampleBlankPaper", withExtension: "pdf"),
              let schemeURL = bundle.url(forResource: "SampleMarkingScheme", withExtension: "pdf"),
              let studentURL = bundle.url(forResource: "Chan Tai Man", withExtension: "pdf")
        else { return nil }

        let folder = ClassFolder(name: sampleFolderName, colorHex: "0288D1", sortOrder: -1)
        context.insert(folder)
        UserDefaults.standard.set(folder.id.uuidString, forKey: sampleFolderDefaultsKey)

        let assignment = Assignment(title: "Sample paper — try marking", maxTotal: 10)
        assignment.classFolder = folder
        assignment.schemeStatus = .ready
        folder.assignments.append(assignment)
        context.insert(assignment)
        try? context.save()

        // Master documents first: the rubric, the blank paper and the crops
        // are all read off these two, exactly as the Drive wizard would.
        _ = try? await AssignmentDocumentLoader.importMasterDoc(
            from: blankURL, kind: .blankPaper, assignment: assignment
        )
        _ = try? await AssignmentDocumentLoader.importMasterDoc(
            from: schemeURL, kind: .scheme, assignment: assignment
        )

        let submission = Submission(
            studentName: "Chan Tai Man",
            originalFilename: "Chan Tai Man.pdf",
            localPdfRelativePath: "",
            status: .queued
        )
        submission.assignment = assignment
        assignment.submissions.append(submission)

        let submissionDir = FileStorageManager.shared.assignmentDirectory(assignment.id)
            .appendingPathComponent("submissions/\(submission.id.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: submissionDir, withIntermediateDirectories: true)
        let destination = submissionDir.appendingPathComponent("original.pdf")
        try? FileManager.default.copyItem(at: studentURL, to: destination)
        submission.localPdfRelativePath =
            "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/original.pdf"

        let images = (try? PDFProcessingService.shared.rasterizePages(of: destination)) ?? []
        for (index, image) in images.enumerated() {
            let relative = "Assignments/\(assignment.id.uuidString)/submissions/\(submission.id.uuidString)/page_\(index).jpg"
            try? PDFProcessingService.shared.saveJPEG(image, toRelative: relative)
            let page = SubmissionPage(
                pageIndex: index,
                imageRelativePath: relative,
                width: Double(image.size.width),
                height: Double(image.size.height)
            )
            page.submission = submission
            submission.pages.append(page)
        }

        // OCR is only for the queued paper a real import would produce. The
        // tutorial rehearses cropping, so it skips it — seconds saved for a
        // teacher who is still reading page one.
        if performOCR {
            let ocrResults = (try? await LocalOCRService.shared.recognizePages(images)) ?? []
            try? LocalOCRService.shared.save(ocrResults, directory: submissionDir)
        }

        try? context.save()
        return folder
    }
}

import Foundation

/// Vision-backed question-area detection, cached per page.
///
/// The on-device OCR could only infer a crop from the printed question number.
/// A vision pass sees the actual layout — where the question ends and where
/// the student's answer sits — so both marking modes use these boxes first and
/// fall back to OCR when the request fails or returns something implausible.
actor PageRegionStore {
    static let shared = PageRegionStore()

    private var cache: [UUID: QuestionRegionSet] = [:]
    private var inFlight: [UUID: Task<QuestionRegionSet?, Never>] = [:]

    /// Cached regions for a page, or nil when this page has not been detected
    /// yet (an empty dictionary means "detected, no questions on this page").
    func cachedRegions(pageID: UUID, refs: [String]) -> [String: QuestionRegion]? {
        dictionary(from: cache[pageID], refs: refs)
    }

    /// Regions for a page, loading from disk or asking the active provider
    /// when needed.
    /// Never throws: a failed detection simply leaves the caller on the OCR
    /// fallback.
    func regions(
        pageID: UUID,
        pageIndex: Int,
        imageRelativePath: String,
        refs: [String]
    ) async -> [String: QuestionRegion]? {
        if let existing = dictionary(from: cache[pageID], refs: refs) {
            return existing
        }

        let asked = Set(refs.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        let imageURL = FileStorageManager.shared.resolve(imageRelativePath)
        let directory = imageURL.deletingLastPathComponent()
        let fileURL = directory.appendingPathComponent("regions_page_\(pageIndex).json")

        if let data = try? Data(contentsOf: fileURL),
           var stored = try? JSONDecoder().decode(QuestionRegionSet.self, from: data),
           stored.version == QuestionRegionSet.currentVersion,
           stored.regions.contains(where: { asked.contains($0.questionRef) }) {
            // Boxes written before the refiner existed end where the model
            // guessed. Re-fit them on read, from the page's own OCR lines, so
            // a cache hit gets the same geometry a fresh detection would.
            let ocrURL = directory.appendingPathComponent("ocr_page_\(pageIndex).json")
            let blocks = (try? JSONDecoder().decode(
                OCRPageResult.self,
                from: (try? Data(contentsOf: ocrURL)) ?? Data()
            ))?.blocks ?? []
            let refined = AnswerRegionRefiner.refine(stored.regions, ocrBlocks: blocks)
            if refined != stored.regions {
                stored.regions = refined
                if let encoded = try? JSONEncoder().encode(stored) {
                    try? encoded.write(to: fileURL, options: .atomic)
                }
            }
            cache[pageID] = stored
            return dictionary(from: stored, refs: refs)
        }

        // UI tests and mock runs must never spend tokens or wait on a network.
        // A capture run that is willing to pay for detection opts back in with
        // -allowRegions, which is how the screenshots show real outlined
        // answers instead of a paper with none.
        let arguments = ProcessInfo.processInfo.arguments
        let allowedInTests = arguments.contains("-allowRegions")
        guard !arguments.contains("-mockMarking"),
              allowedInTests || !arguments.contains("-uiTesting"),
              let data = try? Data(contentsOf: imageURL)
        else { return nil }

        if let existing = inFlight[pageID] {
            let set = await existing.value
            return dictionary(from: set, refs: refs)
        }

        let ocrURL = directory.appendingPathComponent("ocr_page_\(pageIndex).json")
        let ocr = (try? JSONDecoder().decode(
            OCRPageResult.self,
            from: (try? Data(contentsOf: ocrURL)) ?? Data()
        ))
        let payload = PagePayload(
            pageIndex: pageIndex,
            jpegBase64: data.base64EncodedString(),
            ocrFullText: ocr?.fullText ?? "",
            ocrBlocks: ocr?.blocks ?? []
        )

        let task = Task<QuestionRegionSet?, Never> {
            // The factory is the single switch for provider choice; this
            // path must not construct one adapter directly.
            let provider = MarkingProviderFactory.make()
            return try? await provider.detectQuestionRegions(
                page: payload,
                pageIndex: pageIndex,
                questionRefs: refs
            )
        }
        inFlight[pageID] = task
        let detected = await task.value
        inFlight[pageID] = nil

        guard var detected else { return nil }
        // A model can return the same ref twice under different spellings
        // ("1(a)" / "1 a"). Keep the first box per ref before caching: the
        // dictionary build below traps on duplicates, and a written file
        // would then crash every later open of this page.
        var seen = Set<String>()
        detected.regions = detected.regions.filter { seen.insert($0.questionRef).inserted }
        detected.regions = AnswerRegionRefiner.refine(detected.regions, ocrBlocks: ocr?.blocks ?? [])
        cache[pageID] = detected
        if let encoded = try? JSONEncoder().encode(detected) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
        return dictionary(from: detected, refs: refs)
    }

    /// Fixture only: write the answer areas a seeded paper already knows.
    ///
    /// The demo and test papers ship with their marks placed by hand, so the
    /// canvas can outline the same areas a vision pass would have found —
    /// without a token, a network call, or a cache miss on every screenshot.
    /// Nothing here runs for a real paper: a teacher's pages come through
    /// regions(...) and the provider.
    func seed(
        pageID: UUID,
        pageIndex: Int,
        imageRelativePath: String,
        set: QuestionRegionSet
    ) async {
        cache[pageID] = set
        let directory = FileStorageManager.shared
            .resolve(imageRelativePath)
            .deletingLastPathComponent()
        let fileURL = directory.appendingPathComponent("regions_page_\(pageIndex).json")
        guard let encoded = try? JSONEncoder().encode(set) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? encoded.write(to: fileURL, options: .atomic)
    }
    /// Cache hit: a stored set of the current shape that answers at least one
    /// of the questions being asked about.
    ///
    /// It used to demand an exact match on the whole requested ref list, and
    /// that list changes as the rubric loads — the page outlines itself while
    /// the specs are still arriving, so the detection was made for one list
    /// and the canvas then asked with another. Every mismatch threw away a
    /// good detection and started a fresh vision pass, and a page drawn
    /// mid-pass fell back to anchor rectangles. A stored set for this page is
    /// this page's geometry: the refs that are there are used, and a question
    /// the pass never answered is backfilled as before.
    private func dictionary(
        from set: QuestionRegionSet?,
        refs: [String]
    ) -> [String: QuestionRegion]? {
        guard let set,
              set.version == QuestionRegionSet.currentVersion
        else { return nil }
        let asked = Set(refs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard set.regions.contains(where: { asked.contains($0.questionRef) }) else { return nil }
        return Dictionary(
            set.regions.map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

/// Moves the AI's mark anchors onto the answer box the vision pass found.
///
/// A mark is drawn at the right edge of the answer, level with it. When the
/// stored anchor sits outside that box — the AI guessed, or a missing question
/// was backfilled from the rubric — the box wins.
@MainActor
enum QuestionRegionAnchoring {
    @discardableResult
    static func apply(
        _ regionsByPage: [Int: [String: QuestionRegion]],
        to submission: Submission
    ) -> Bool {
        var changed = false
        for result in submission.results {
            guard let regions = regionsByPage[result.pageIndex],
                  let region = regions[result.questionRef]
            else { continue }
            let box = region.answerBox
            let horizontallyOff = result.anchorX < box.minX - 0.01
                || result.anchorX > box.maxX + 0.08
            let verticallyOff = result.anchorY < box.minY - 0.02
                || result.anchorY > box.maxY + 0.02
            // A backfilled rubric row has no real anchor yet.
            let placeholder = result.questionSpecId != nil
            guard horizontallyOff || verticallyOff || placeholder else { continue }

            result.anchorX = min(max(box.maxX + 0.012, 0.03), 0.97)
            result.anchorY = min(max(box.midY, 0.02), 0.98)
            changed = true
        }
        return changed
    }
}

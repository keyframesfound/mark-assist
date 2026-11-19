import Foundation

/// DeepSeek-backed question-area detection, cached per page.
///
/// The on-device OCR could only infer a crop from the printed question number.
/// A vision pass sees the actual layout — where the question ends and where
/// the student's answer sits — so both marking modes use these boxes first and
/// fall back to OCR when the request fails or returns something implausible.
actor PageRegionStore {
    static let shared = PageRegionStore()

    private var cache: [UUID: QuestionRegionSet] = [:]
    private var inFlight: [UUID: Task<QuestionRegionSet?, Never>] = [:]
    /// Layout boxes shared across every student of an on-worksheet
    /// assignment, keyed "<assignmentUUID>#<pageIndex>".
    private var sharedCache: [String: QuestionRegionSet] = [:]
    private var sharedInFlight: [String: Task<QuestionRegionSet?, Never>] = [:]

    /// Cached regions for a page, or nil when this page has not been detected
    /// yet (an empty dictionary means "detected, no questions on this page").
    func cachedRegions(pageID: UUID, refs: [String]) -> [String: QuestionRegion]? {
        dictionary(from: cache[pageID], refs: refs)
    }

    /// Regions for a page, loading from disk or asking DeepSeek when needed.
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

        let signature = QuestionRegionSet.signature(for: refs)
        let imageURL = FileStorageManager.shared.resolve(imageRelativePath)
        let directory = imageURL.deletingLastPathComponent()
        let fileURL = directory.appendingPathComponent("regions_page_\(pageIndex).json")

        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(QuestionRegionSet.self, from: data),
           stored.version == QuestionRegionSet.currentVersion,
           stored.refsSignature == signature {
            cache[pageID] = stored
            return dictionary(from: stored, refs: refs)
        }

        // UI tests and mock runs must never spend tokens or wait on a network.
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-mockMarking"),
              !arguments.contains("-uiTesting"),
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
            let provider = OpenAICompatibleProvider(config: .current())
            return try? await provider.detectQuestionRegions(
                page: payload,
                pageIndex: pageIndex,
                questionRefs: refs
            )
        }
        inFlight[pageID] = task
        let detected = await task.value
        inFlight[pageID] = nil

        guard let detected else { return nil }
        cache[pageID] = detected
        if let encoded = try? JSONEncoder().encode(detected) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
        return dictionary(from: detected, refs: refs)
    }

    // MARK: - Assignment-scoped layout cache (on-worksheet mode)

    /// Cached boxes for one *layout* page, shared by every student of an
    /// on-worksheet assignment. On-worksheet papers print the same question and
    /// answer geometry, so detection is memoised per assignment page instead of
    /// being repeated for every student's copy of it.
    func cachedAssignmentRegions(
        assignmentID: UUID,
        pageIndex: Int,
        refs: [String]
    ) -> [String: QuestionRegion]? {
        let key = Self.assignmentKey(assignmentID, pageIndex)
        if let existing = dictionary(from: sharedCache[key], refs: refs) {
            return existing
        }
        let signature = QuestionRegionSet.signature(for: refs)
        guard let data = try? Data(contentsOf: Self.assignmentRegionsFile(assignmentID, pageIndex)),
              let stored = try? JSONDecoder().decode(QuestionRegionSet.self, from: data),
              stored.version == QuestionRegionSet.currentVersion,
              stored.refsSignature == signature
        else { return nil }
        sharedCache[key] = stored
        return dictionary(from: stored, refs: refs)
    }

    /// Regions for one layout page, detecting and caching them once per
    /// assignment. The first caller's page image is the sample; every other
    /// student on the same assignment page reuses the result.
    func assignmentRegions(
        assignmentID: UUID,
        pageIndex: Int,
        imageRelativePath: String,
        refs: [String]
    ) async -> [String: QuestionRegion]? {
        if let existing = cachedAssignmentRegions(
            assignmentID: assignmentID,
            pageIndex: pageIndex,
            refs: refs
        ) {
            return existing
        }

        let key = Self.assignmentKey(assignmentID, pageIndex)
        let imageURL = FileStorageManager.shared.resolve(imageRelativePath)

        // UI tests and mock runs must never spend tokens or wait on a network.
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-mockMarking"),
              !arguments.contains("-uiTesting"),
              let data = try? Data(contentsOf: imageURL)
        else { return nil }

        if let existing = sharedInFlight[key] {
            let set = await existing.value
            return dictionary(from: set, refs: refs)
        }

        let ocrURL = imageURL.deletingLastPathComponent()
            .appendingPathComponent("ocr_page_\(pageIndex).json")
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
            let provider = OpenAICompatibleProvider(config: .current())
            return try? await provider.detectQuestionRegions(
                page: payload,
                pageIndex: pageIndex,
                questionRefs: refs
            )
        }
        sharedInFlight[key] = task
        let detected = await task.value
        sharedInFlight[key] = nil

        guard let detected else { return nil }
        sharedCache[key] = detected
        if let encoded = try? JSONEncoder().encode(detected) {
            try? encoded.write(to: Self.assignmentRegionsFile(assignmentID, pageIndex), options: .atomic)
        }
        return dictionary(from: detected, refs: refs)
    }

    private static func assignmentKey(_ assignmentID: UUID, _ pageIndex: Int) -> String {
        "\(assignmentID.uuidString)#\(pageIndex)"
    }

    private static func assignmentRegionsFile(_ assignmentID: UUID, _ pageIndex: Int) -> URL {
        FileStorageManager.shared.assignmentDirectory(assignmentID)
            .appendingPathComponent("regions_shared_page_\(pageIndex).json")
    }

    private func dictionary(
        from set: QuestionRegionSet?,
        refs: [String]
    ) -> [String: QuestionRegion]? {
        guard let set,
              set.version == QuestionRegionSet.currentVersion,
              set.refsSignature == QuestionRegionSet.signature(for: refs)
        else { return nil }
        return Dictionary(uniqueKeysWithValues: set.regions.map { ($0.questionRef, $0) })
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

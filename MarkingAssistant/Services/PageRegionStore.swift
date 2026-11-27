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
    func cachedRegions(
        pageID: UUID,
        refs: [String],
        imageFingerprint: String? = nil
    ) -> [String: QuestionRegion]? {
        dictionary(
            from: cache[pageID],
            refs: refs,
            imageFingerprint: imageFingerprint
        )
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
        let imageURL = FileStorageManager.shared.resolve(imageRelativePath)
        let imageData = try? Data(contentsOf: imageURL)
        let fingerprint = imageData.map(QuestionRegionSet.fingerprint(for:))

        if let existing = dictionary(
            from: cache[pageID],
            refs: refs,
            imageFingerprint: fingerprint
        ) {
            return existing
        }

        let signature = QuestionRegionSet.signature(for: refs)
        let directory = imageURL.deletingLastPathComponent()
        let fileURL = directory.appendingPathComponent("regions_page_\(pageIndex).json")

        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(QuestionRegionSet.self, from: data),
           stored.version == QuestionRegionSet.currentVersion,
           stored.refsSignature == signature,
           stored.imageFingerprint == fingerprint {
            cache[pageID] = stored
            return dictionary(
                from: stored,
                refs: refs,
                imageFingerprint: fingerprint
            )
        }

        // UI tests and mock runs must never spend tokens or wait on a network.
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-mockMarking"),
              !arguments.contains("-uiTesting"),
              let data = imageData
        else { return nil }

        if let existing = inFlight[pageID] {
            let set = await existing.value
            return dictionary(from: set, refs: refs, imageFingerprint: fingerprint)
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
        detected.imageFingerprint = fingerprint
        detected.regions = QuestionRegion.filterGrounded(
            detected.regions.filter(\.isPlausible),
            ocrBlocks: payload.ocrBlocks
        )
        cache[pageID] = detected
        if let encoded = try? JSONEncoder().encode(detected) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
        return dictionary(from: detected, refs: refs, imageFingerprint: fingerprint)
    }

    private func dictionary(
        from set: QuestionRegionSet?,
        refs: [String],
        imageFingerprint: String? = nil
    ) -> [String: QuestionRegion]? {
        guard let set,
              set.version == QuestionRegionSet.currentVersion,
              set.refsSignature == QuestionRegionSet.signature(for: refs)
        else { return nil }
        if let imageFingerprint, set.imageFingerprint != imageFingerprint {
            return nil
        }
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

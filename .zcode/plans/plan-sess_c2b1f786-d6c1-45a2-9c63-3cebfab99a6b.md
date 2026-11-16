## Context

The screenshot shows AI mark badges floating in empty space below the last question and overlapping question text. Root cause: `markSubmission` asks the AI to return `page_index` + `anchor_x/y`, and `MarkingQueueActor.swift:131-136` stores them verbatim — the model hallucinated, placing page-2 questions' marks on page 1 ("marks on questions that don't exist") and picking anchors near question text instead of the student's answer. The app already runs on-device Vision OCR per page with normalized 0–1 coordinates (`LocalOCRService`, `OCRTextBlock`), so mark placement can be computed deterministically instead of trusted from the AI. User chose placement style: **tick just below the last line of the answer, aligned with the answer's left edge**.

## Changes

### 1. New `MarkingAssistant/Services/AnchorPlacementService.swift`
- `place(_:rubric:ocrPages:pageCount:layoutMode:)` — maps each `MarkedQuestion` to a corrected `(pageIndex, anchorX, anchorY)`:
  - **Page**: `on_worksheet` → rubric spec's `blankPageIndex` (deterministic — answers are on the worksheet; kills the wrong-page bug). `separate_sheets` → AI's page clamped to `0..<pageCount`, falling back to the spec's page. Match specs by normalized ref (lowercase, strip spaces); process longer refs first and **claim** OCR blocks so two questions can't anchor to the same block.
  - **Ref block**: first unclaimed OCR block on the page whose normalized text starts with the normalized ref (handles `1(a)` and `1a`).
  - **Zone**: from the ref block's bottom to the next ref-pattern block's top on that page (generic `\d([a-z])`-style prefix), else page bottom (0.97).
  - **Anchor** (user's choice): lowest OCR block whose midY falls inside the zone (the student's last answer line, or the question's last printed line if unanswered) → `x = block.minX`, `y = block.maxY + 0.01`, kept above the zone bottom; if no blocks in the zone, `x = refBlock.minX`, `y = zoneTop + min(0.05, zoneHeight×0.4)`. Clamp to `[0.03, 0.97]`.
  - **Fallback** (no ref block found — e.g. `separate_sheets`): keep the AI anchor, clamped, on the corrected page.
- `repairAnchors(for:in:) async` — repair pass for **already-marked** submissions (e.g. Wong Siu Ling): loads OCR via `LocalOCRService.shared.loadResults(directory:pageCount:)` from `FileStorageManager.shared.resolve(submission.localPdfRelativePath).deletingLastPathComponent()`, recomputes placement for each existing `QuestionResult` (its current anchor acts as the AI fallback), writes back only changed values (idempotent, no-op when nothing moves). Skips when status is `.marking` or OCR/pages are missing. For results with no matching spec: keep page, clamp anchors.

### 2. Wire into the pipeline — `MarkingQueueActor.swift`
In the completion block (~line 130), load the submission's OCR results once and run `AnchorPlacementService.place` over `output.questions` before creating `QuestionResult`s. Mock provider output goes through the same path, so demo data improves too.

### 3. Tighten the marking prompt — `AIMarkingService.swift:231-240`
Specify: `page_index` is the 0-based index of the attached student page images; the anchor must point at the student's handwritten answer for that question, never printed question text. Improves the fallback path and `separate_sheets` mode.

### 4. Repair hook — `MarkingWorkspaceView.swift`
In `.onAppear` and `.onChange(of: current.id)`: `Task { await AnchorPlacementService.repairAnchors(for: current, in: modelContext) }` so existing submissions re-anchor themselves on open.

No changes needed in `PageCompositeView`/`AISuggestionBadgeView`/`ExportService` — they all read `result.anchorX/anchorY`, which now hold grounded positions.

## Verification

1. `xcodegen generate` (new file into target), build the scheme.
2. `xcrun simctl uninstall <udid> com.markassist.MarkingAssistant` first (stale-container gotcha), then run the default suite: `xcodebuild -project MarkingAssistant.xcodeproj -scheme MarkingAssistant -destination 'platform=iOS Simulator,id=A8AFB23F-7B34-4384-9E1E-8522EA73D3BE' test` (expect 4 passed / 2 MA_LIVE-skipped).
3. Visual check: run `-only-testing:MarkingAssistantUITests/LibraryFlowUITests/testMockMarkingPipeline` and `testMarkingCanvasFlow`, export the `05-canvas-badges` attachment from the xcresult and confirm ticks sit under each answer and none float in empty space.
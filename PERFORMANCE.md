# Performance — MarkingAssistant

Measured work, not an opinion column. Every number below comes from
`MarkingAssistantTests/PerformanceProbeTests.swift` on an iPad Pro 11-inch (M4)
simulator. Run them yourself:

```sh
# Debug (what ⌘R gives you)
xcodebuild test -project MarkingAssistant.xcodeproj -scheme MarkingAssistant \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4),OS=18.2' \
  -only-testing:MarkingAssistantTests/PerformanceProbeTests

# Release (what TestFlight ships) — testability must be on for @testable import
xcodebuild test -project MarkingAssistant.xcodeproj -scheme MarkingAssistant \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4),OS=18.2' \
  -only-testing:MarkingAssistantTests/PerformanceProbeTests \
  -configuration Release ENABLE_TESTABILITY=YES
```

The tests print greppable lines: `PERF|<label>|<µs per iteration>|us|<iterations>`.

**A number on the M4 simulator is a floor, not a prediction.** An A12/A13-class
iPad on iOS 17 runs the same Swift 2–4× slower, and the main thread has half the
frame budget at ProMotion. Read the ratios, not the absolute values.

---

## 1. What the numbers said

### The spike you actually feel

| Probe | Debug before | Debug after | Release |
|---|---|---|---|
| `PageImage.forceDecode-1600px` — decode one stored page | **5 040 µs** | 5 625 µs (unchanged — moved off the main thread) | **5 337 µs** |
| `PageImage.decodeAndDrawAtPageSize` | **5 663 µs** | — | 5 712 µs |

A 1600px page JPEG costs ~5 ms to decode, and `-O` does not help: that is ImageIO,
not Swift. It used to run **inside `PageCompositeView.body`**, so every page that
entered the draw path on a cache miss blocked the main thread for ~5 ms — most of
a 120 Hz frame, and on an iPad two frames or more. With an unbounded `NSCache`
(retaining every decoded page as ~7 MB of RGBA), a class of 30 students × 5 pages
could pin >1 GB of bitmaps, which is its own source of jetsam and allocator spikes.

Now: decode happens on a detached task, the cache is cost-limited to 256 MB, and
the page draws as a correctly-sized placeholder for a single runloop turn.

### Work that ran per `body` pass, per scroll tick

| Probe | Debug before | Debug after | Release after |
|---|---|---|---|
| `ScoreBoxLayout.body-pass-…` (margin + size + placement for 10 marks on a 60-line page) | **514 µs** × 11 accesses | **46 µs** × 1 access | 24 µs × 11 → **2.2 µs** × 1 |
| `ResultLookup` per box (linear `first(where:)` scan, 22×) | 13 µs | 0 (dictionary, built once) | 0 |
| `Assignment.crops` getter | 68.0 µs | **0.6 µs** | 0.3 µs |
| `Assignment.hasCompleteCropLayout` | 218.4 µs | **11.5 µs** | 3.7 µs |
| `Assignment.usesCropFeed` | 219.1 µs | **12.0 µs** | 4.0 µs |
| `MarkingProfile.referenceFiles` getter | 9.2 µs | **0.5 µs** | 0.2 µs |
| `PageStack.contentSignature` | 7.9 µs | 8.2 µs (now hashed, not string-joined) | 8.0 µs |

`Assignment.crops` decoded JSON **and sorted** on every read, and was read from
`body` on both the assignment detail screen and the feed — `hasCompleteCropLayout`
read it *three times* for one boolean. One screen open was ~4–6 full decodes of
the crop layout; now it is one decode, memoised on the stored `Data` and
invalidated automatically when SwiftData rewrites `cropLayoutData`.

---

## 2. What changed

| File | Change |
|---|---|
| `Services/PDFProcessingService.swift` | `NSCache` gains `totalCostLimit = 256 MB` and per-object `cost`; new `pageImage(relativePath:maxPixelSize:) async` decodes via `CGImageSourceCreateThumbnailAtIndex` inside `Task.detached`. `loadPageImage` kept for export/OCR callers. |
| `Views/MarkingCanvas/PageCompositeView.swift` | Page bitmap loaded in `.task(id:)` instead of inside `body`; `scoreBoxes`, `margin` and a `[String: QuestionResult]` index hoisted to one computation per pass; 8 linear result scans → dictionary lookups. |
| `Models/Assignment.swift` | `crops` memoised in `@Transient` state keyed on `cropLayoutData`; `hasCompleteCropLayout` / `uncoveredQuestionRefs` read it once. |
| `Models/MarkingProfile.swift` | `referenceFiles` memoised the same way, keyed on `referenceFilesJSON`. |
| `Views/MarkingCanvas/BookmarkOverlayView.swift` | Drag renders from `draftRect`; `bookmark.rect` written **once** on `.onEnded`. |
| `Views/MarkingCanvas/AnswerCropView.swift` | Drag renders from `draftAnchors`; `anchorX/anchorY` written **once** at drag end. Score boxes and badges follow the draft, so nothing lags the finger. |
| `Views/MarkingCanvas/MarkingWorkspaceView.swift` | `zoomPercent` / `visiblePage` moved off the workspace's `@State` into an `@Observable PageViewportState`; the tool rail is now its own `WorkspaceRail` view, the only observer. A zoom tick or page change no longer re-evaluates the workspace body, so it no longer rebuilds `reviewPages`, the sidebar, or the hosted page stack mid-gesture. |
| `Views/MarkingCanvas/PageZoomScroller.swift` | `contentSignature` folds ids into a `Hasher` instead of building five joined strings per update. Same re-host condition, same guard. |
| `Views/MarkingCanvas/QuestionFeedView.swift` | Card frames moved into a non-publishing reference box, de-duplicated and rate-limited to 10 Hz (readers call `settle()` first, so jumps never read a stale map); `sections`, `decidedCount` and `answerSlices` computed once per pass instead of per card/header/chip. |

Verification:

- `MarkingAssistantTests` — **119 tests, 0 failures**. Probe output before/after
  is in §1.
- `LibraryFlowUITests` — 20 run, 2 skipped, **8 failures**. All 8 reproduce
  identically on the pre-change tree (checked out in a worktree at `HEAD` with
  the same working-copy patch applied): `testErasingATickLowersTheMark`,
  `testHighlightChooserOpensBelowTheRail`, `testMarkingCanvasFlow`,
  `testMockDriveWizardFlow`, `testQuestionByQuestionReview`,
  `testQuiz2CFeedUsesSquareRightSidedBoxes`,
  `testTappingAScoreBoxOpensItsReasoning`, `testToolbarStaysClearOfTheDrawer`.
  They are pre-existing drift between the in-flight UI work and the tests, not
  regressions from this change. `testZoomAndScrollNavigation`,
  `testBookmarkDragAndMarkReasoning`, `testMockMarkingPipeline`, `testLibraryFlow`
  and 6 others pass, and the canvas screenshot from that run shows pages,
  score boxes and highlights rendering correctly through the async loader.

---

## 3. Still on the table (ranked, not done)

These are the ones I would do next, in this order. Each states what it buys and
what it costs, because the cost is why they are not in the same commit as the
nine above.

### 3.1 A render window in the page stack — biggest remaining win

`PageStackView` (`PageZoomScroller.swift:98`) is a plain `VStack`: **every** page
of the paper is mounted at once, each with a live `PKCanvasView`, a badge per
mark, score boxes, and a decoded bitmap. A 12-page paper at 5× zoom is 12
PencilKit canvases being transformed and re-rasterised together.

Keep the `VStack` (a lazy stack cannot size itself inside the hosted controller,
and the stack's height must stay deterministic for `pageTopOffsets`), but render
a placeholder with the page's exact aspect ratio — `fitSize` and `pageTopOffsets`
already compute heights from `pageSizes` alone — for every page outside
visible ± 1. Scroll extent stays correct because the geometry never depended on
the content.

*Buys:* constant cost per paper regardless of length. *Costs:* window bookkeeping
against `currentPagePosition()`, plus a risk of blank flashes while jumping. This
is the one I would profile first on the device before writing.

### 3.2 Migrate `CanvasToolController` to `@Observable`

`CanvasToolController.swift:139` is one `ObservableObject` with five `@Published`
fields subscribed to by the workspace, the scroller, every page, every crop card,
every student card (30+ subscribers). Changing any field re-renders all of them.
iOS 17 target ⇒ `@Observable` gives per-property tracking. Touches ~15 files.

### 3.3 Get IO off `@MainActor`

- `ExportService.exportAll` (`:167`) is `@MainActor` and does, in one call: CSV
  write, a duplicate CSV build, a full synchronous render of every paper
  (`loadPageImage` + `UIGraphicsImageRenderer` per page), PDF writes, then CRC32
  over every byte of every PDF for the zip. `uploadAllToDrive` (`:202`) renders
  each paper on the main thread between uploads.
- `FileStorageManager.totalSizeBytes()` walks and `stat`s the whole tree;
  `SettingsView` calls it in a `.task` on the main actor.
- `ImportLog.write` opens/writes/seeks a `FileHandle` **per log line**.
  `GoogleDriveService.swift:356` writes whole PDFs on main.

Snapshot to value types on the main actor, do the work in `Task.detached` —
`MarkedPDFSyncService.swift:63` already shows the pattern.

### 3.4 Import rasterises each page three times

`PDFProcessingService.swift:49` (thumbnail), `LocalOCRService.swift:118` (second
rasterisation at 2000–2400 px), then `downscaled` to 1600 for storage
(`:126`). Rasterise once at OCR resolution and downsample that bitmap: ~⅓ less
import CPU, and a shorter window where import competes with the UI.

### 3.5 Cheap hygiene (one pass)

| # | Item | Where |
|---|---|---|
| 1 | `Timer.publish(every: 0.5)` drives toolbar undo state twice a second, forever | `MarkingToolBar.swift:46`, `:91` |
| 2 | `PKDrawing` fully encoded on main per ink broadcast, only to test `!=` | `CanvasToolController.swift:568` |
| 3 | `NSLog` on hot paths (layout, zoom, every content update) | `PageZoomScroller.swift:252`, `:322`; `CanvasToolController.swift:616`, `:808`, `:862`; `ScoreScribbleBox.swift:230` |
| 4 | `quickImage` decodes and crops a full page on main for a small band | `CropImageCache.swift:62` |
| 5 | Crop cache key uses raw `Int(width)` while the bucket is 50 pt → task churn | `AnswerCropView.swift:382` vs `CropImageCache.swift:134` |
| 6 | `ForEach(scoreBoxes.indices, id: \.self)` gives positional identity to a recomputed array | `PageCompositeView.swift:85` |
| 7 | Eager `HStack` for the class shelf | `DocumentsHomeView.swift:98` |
| 8 | `Date.FormatStyle` built per card per pass | `Format.swift:19` |
| 9 | `WrittenMarkRecognizer` runs `.fast` **then** `.accurate` even when `.fast` already produced a fraction | `WrittenMarkRecognizer.swift:96` |
| 10 | `backfillMissingResults` + `reconcile` over the whole class on every appearance of the detail screen | `AssignmentDetailGridView.swift:166` |
| 11 | `PageRegionStore` never deletes a stale region file on version mismatch → re-detect loop | `PageRegionStore.swift:43`, `:111` |
| 12 | Unbounded `reanchoredSubmissions` set grows for the session | `MarkingWorkspaceView.swift:873` |

---

## 5. Second pass — main-thread IO, polling and full-size decodes

Measured the same way (Debug, iPad Pro 11" M4 sim).

| Probe | Before | After |
|---|---|---|
| `ImportLog.write-line` — one log line from main-actor import code | **198 µs** | **15 µs** (buffered, flushed off-main) |
| `FileStorageManager.totalSizeBytes` (120 files) — paid on Settings open | **15.4 ms** on main | detached; caller only awaits |
| `PDFProcessing.downscale-2400to1600` | 8.1 ms | unchanged — only used by the two master docs, per §3.4 correction |

Also in this pass:

- **Export** (`ExportService.exportAll` / `uploadAllToDrive`): models are snapshotted into `Sendable` value types on the main actor, then rasterising, PDF writing, zipping and CRC32 run in `Task.detached`. The duplicate CSV build was removed. Status flips back on the main actor for the IDs actually written.
- **Ink** (`CanvasToolController`): the per-broadcast `PKDrawing.dataRepresentation()` equality check is gone. Canvases now exchange a cheap signature (stroke count, total points, tail bounds) inside the existing `.pageInkChanged` payload; the full encode happens once, off-main, on the debounced save.
- **Toolbar** (`MarkingToolBar`): the 0.5 s `Timer.publish` poll for undo/redo state is replaced by `NSUndoManagerDidUndoChange` / `DidRedoChange` / `DidCloseUndoGroup`, a canvas-identity change notification, and the existing ink-settled notification.
- **Page layers**: the question-mode student label used `.ultraThinMaterial` — a backdrop blur inside a zooming scroll view, one per page — now a solid fill.
- **Library**: class shelf is `LazyHStack`; `recentWork`, `favorites`, `submissions`, `bookmarkRows` and `Date.FormatStyle` are computed once per pass instead of per card/row/read.
- **Thumbnails**: grids, bookmark rows, master-doc cards and the shelf now decode via `PDFProcessingService.thumbnail(relativePath:maxPixelSize:)` — ImageIO straight to display size, bucketed to 100 px, own 64 MB cache. Previously every 34–144 pt card decoded a full 1600 px page (~5.3 ms each, 120 of them for a class of thirty).
- **OCR**: the streaming pass opens one `PDFDocument` per paper instead of one per page (120 parses → 30 for a class of thirty).

### Corrected: import does not rasterise every page three times

`PageRegionStore` aside, the call graph shows: master documents render once at OCR resolution and downsample to stored size; student papers render **twice** (stored size for the page image, then OCR resolution). `rasterizePages` — the "thumbnail pass" named in the earlier audit — is never called by import.

The one removable student render is `GoogleDriveService.storeSubmissionData`: it renders at stored size and then the OCR pass renders the same page again. Folding it into `handlePage` would halve import PDF renders, but that path has no automated coverage, so it is left as a deliberate change with its own verification.

### Still open

`ClassGridView.swift:81` and `CropSetupView.swift:757` keep the synchronous full-page decode (one is a full-size display path; the other is a small grid that should get the same treatment), and the render window (§3.1) remains the largest single win available.

---

## 4. Verify on the actual iPad

The simulator cannot show you hitches, only CPU. On the device, Release build:

1. Xcode → Product → Scheme → Run → Build Configuration = **Release**. Most
   "it's laggy" reports are a ⌘R Debug run with `-Onone` (`project.pbxproj:994`),
   which is 2–5× slower than what TestFlight installs. Confirm this first — it
   changes the whole diagnosis.
2. Instruments → **Animation Hitches**, record while: scrolling the page stack,
   pinch-zooming, opening a paper, and scrolling the question feed. Hitch time
   ratio should be near 0 ms/s; anything above ~5 ms/s is a visible spike.
3. Instruments → **Time Profiler** on the same run, plus the **SwiftUI**
   instrument (View Body counts). If `PageCompositeView.body` still dominates,
   §3.1 is the fix. If `CanvasToolController.objectWillChange` dominates, §3.2.
4. Compare against the numbers in §1: if the device shows per-body cost ~50× the
   Release column, you are on a Debug build.

Proposal for the first session after this one: profile, then land §3.1 alone
behind a measurement, not behind a feeling.

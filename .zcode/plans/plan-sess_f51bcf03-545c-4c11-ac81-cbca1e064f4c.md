## Context

The app currently works but the flow doesn't match how teachers actually use it: assignment creation is local-file based, marking starts only after manual rubric confirmation, there's no stop/resume for the AI queue, and the iOS 26 split-view chrome eats screen space. You want: a Drive-first flow (work folder → scheme/blank → auto-import → auto-mark with pause/resume + refresh), a Copilot-style review screen (accept/decline on semitransparent AI marks, plus a draggable bookmark rectangle), and a Goodnotes-style dark UI (narrow dark sidebar, big content area, real thumbnails — "less AI looking"). Per your answers: rubric confirmation is skipped (fully automatic), pen tools stay visible, dark theme, bookmarks get an assignment-level list.

Good news from exploration: the pipeline seams already exist — `Assignment.blankPaperDriveFileId`/`schemeDriveFileId` are unused fields awaiting this feature, `GoogleDriveService.listChildren` is already generic, `syncSubmissions` dedupes by md5 and auto-queues, and the review loop is already ghost-ink → accept/decline.

## Design language shift

Add Goodnotes-dark tokens to `Views/Components/DesignSystem.swift` (`GNSurface.sidebar #1A1A1C`, `GNSurface.canvas`, `GNSurface.card`, `GNAccent.blue` for primary buttons). Force dark at the app root (`.preferredColorScheme(.dark)` in `MarkingAssistantApp.swift`) so paper cards stay the hero on charcoal chrome. Keep red pen ink = teacher decisions, violet = AI suggestions (unchanged semantics). Remove violet AI chrome from library screens — AI look stays only on the paper.

## 1. Goodnotes shell (rewrite `Views/Library/LibrarySplitView.swift`)

Replace `NavigationSplitView` with a custom `HStack` shell: fixed 230pt dark sidebar (icon + label rows: **Documents**, **Favorites**, **Marking Profiles**, **Settings**; selected row = gray rounded highlight, Goodnotes-style) + detail `NavigationStack`. 

- **Documents home** (new `Views/Library/DocumentsHomeView.swift`): Goodnotes top bar — large title, "+ New" blue pill (menu: New Class / Add Work), grid of class-folder cards (Goodnotes-style colored folder glyph using `MAClassPalette` color) + loose assignment cards with **real page-0 thumbnails** via `PDFProcessingService.loadPageImage` (replacing the fake `WorksheetPlaceholder`), title, date, status, star toggle. Tap folder → existing `ClassGridView` (reskinned dark, same grid).
- **Favorites**: new `Assignment.isFavorite: Bool` (@Query filter). Star toggles on cards.
- Reuse `NewClassSheet`, `ProfileListView`, `SettingsView` as-is.

## 2. Drive-first import flow

- **`DriveFilePickerSheet.swift`** (new): sibling of existing `DriveFolderPickerSheet` — same breadcrumb browser but lists **PDF files** (`listChildren(of: "", mimeType: "application/pdf")`), single-select, returns `(fileID, name, md5)`. Both pickers get a `-mockDrive` route (below).
- **Rewrite `NewAssignmentWizardSheet.swift`** → 3-step "Add Work": ① Student Work — pick the Drive folder (embed folder picker; shows "N PDFs found" after listing) ② Scheme & Blank — two slots, each opens the file picker (breadcrumb starts in the work folder) ③ Details — title (defaults to folder name), max total, profile. Create → dismiss → hand off to pipeline. If Google isn't signed in, step 1 shows a Sign in button (`AuthService.signIn`).
- **`Services/AssignmentImportPipeline.swift`** (new) orchestrates after dismissal: download both master PDFs → `AssignmentDocumentLoader.importMasterDoc` (add a `data: Data` overload so Drive bytes flow through the same rasterize+OCR path) → set `blankPaperDriveFileId`/`schemeDriveFileId` (sync exclusion already honors these) → `syncSubmissions` → `extractRubric` auto-confirming to `.ready` (skip `.needsConfirmation`) → auto-start `MarkingQueueActor.processQueued`. Progress surfaces on the assignment screen.
- **`AssignmentDetailGridView`**: add the **marking control capsule** (Start Marking ▸ Pause ⏸ ▸ Resume, wired to queue state) and a prominent **Refresh** button (arrow.triangle.2.circlepath) = `syncFromDriveAndWait` (already auto-marks queued work). Keep "Review Rubric" to edit the auto-extracted rubric later. Submission cards get page-0 thumbnails. Dark reskin.

## 3. Queue pause/resume (`Services/MarkingQueueActor.swift`)

- Add `pause()` (stops dispatching new jobs; in-flight ≤2 finish) + `resume()`; refill loop checks a paused flag. Entry requeues stale `.marking` rows (crash recovery). Set `submission.status = .marking` at dispatch (StatusChip already pulses on it).
- New `Services/MarkingQueueMonitor.swift`: `@MainActor` ObservableObject singleton with `@Published` per-assignment phase (`.marking(done,total) / .paused / .idle`) that the actor calls into — the marking control button + progress bar read this.

## 4. Bookmarks (review-back rectangles)

- **`Models/BookmarkRect.swift`** (new @Model): `pageIndex`, normalized `originX/originY/width/height`, `createdAt`, optional `note`, to-one `Submission`. Additive SwiftData migration (like other models — automatic).
- **`Views/MarkingCanvas/BookmarkOverlayView.swift`** (new): amber semitransparent rounded rect with move drag + corner resize handle + delete; anchored with the same normalized `.position` pattern as `AISuggestionBadgeView` (hosted in `PageCompositeView`'s ZStack above badges). A bookmark toggle button joins `MarkingToolBar` (pan, pens…, bookmark | pager, zoom); while active, page canvases are non-interactive (`CanvasToolController`) and drag creates a rect.
- `PageZoomScroller` content signature + `scrollTo` extended for bookmarks so the detail-screen list can jump to one.
- **Assignment-level list**: "Review Bookmarks" section in `AssignmentDetailGridView` — rows (student · page · snippet thumb), tap → `MarkingWorkspaceView` at that student/page with the bookmark flashed.
- **Review UI slim-down** (`MarkingWorkspaceView`): delete the Scores panel + its toggle (default-on today — this is the AI-looking chrome); keep student switcher, score chip, sparkle "accept all high-confidence" (still just accept), reference drawer, pen tools (per your answer). Decision bubble (`AISuggestionBadgeView`): question + feedback + Accept/Decline only — remove the edit button; add a soft violet highlight capsule behind the verdict for the "semitransparent" feel.

## 5. Mock Drive for offline testing

`-mockDrive` launch arg: `AuthService.signIn()` succeeds instantly and `GoogleDriveService.listChildren/downloadFile` route to an in-memory folder tree seeded from the bundled sample PDFs (student folder with 3 "student name" PDFs + scheme + blank). Lets UI tests run the full wizard → import → mock-marking pipeline with no network/account, mirroring the existing `-mockMarking` pattern.

## 6. Demo data + tests

`DemoData`: seed `isFavorite` on one assignment + a few `BookmarkRect`s. Update `UITests/LibraryFlowUITests.swift`: sidebar navigation → Documents grid, mock-Drive wizard flow through auto-mark (with `-mockMarking`), pause/resume button, bookmark create + list navigation. Keep the existing canvas test patterns (tap-ghost→bubble→Accept; identifiers never on containers).

## Critical files

New: `GNLibrarySidebar`/`DocumentsHomeView`/`DriveFilePickerSheet`/`AssignmentImportPipeline`/`MarkingQueueMonitor`/`BookmarkRect`/`BookmarkOverlayView`. Modified: `LibrarySplitView`, `NewAssignmentWizardSheet`, `AssignmentDetailGridView`, `ClassGridView`, `MarkingQueueActor`, `GoogleDriveService`, `AuthService`, `AssignmentDocumentLoader`, `Assignment.swift` (+isFavorite, +master md5 fields), `MarkingWorkspaceView`, `MarkingToolBar`, `CanvasToolController`, `PageCompositeView`, `PageZoomScroller`, `AISuggestionBadgeView`, `DesignSystem`, `MarkingAssistantApp`, `DemoData`, UI tests.

## Verification

1. `xcodegen generate` then build for the existing simulator (per memory: `xcodebuild -project MarkingAssistant.xcodeproj -scheme MarkingAssistant -destination 'platform=iOS Simulator,id=A8AFB23F-7B34-4384-9E1E-8522EA73D3BE'`).
2. `xcrun simctl uninstall` first (container preservation gotcha), then run the UI test suite; `-mockDrive -mockMarking` suite must pass offline.
3. Manual visual pass: launch with `-seedDemoData`, screenshot via `simctl io screenshot` + `tools/live_viewer.py` to check the Goodnotes look (dark sidebar, thumbnails, folder cards) and the review screen (ghost ink, bubble, bookmark rect).
4. Live check (optional, MA_LIVE scheme) only if you want to spend DeepSeek tokens again.

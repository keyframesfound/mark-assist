# marking-assistant — Master MVP Plan (`plan.md`)

*Status: Locked for implementation · Target: iPadOS 17+ (SwiftUI + SwiftData + PencilKit + PDFKit)*

---

## 1. Product Summary

An **offline-capable, 100% standalone GoodNotes-style iPad app** for teachers and tutors that marks students' handwritten homework with AI assistance.
- **No custom backend / no Supabase:** Everything runs locally on the iPad using **SwiftData**, the local **App Documents filesystem**, **Google Drive REST API**, and a direct **OpenAI-compatible Vision API (configured for DeepSeek / Vision models)**.
- **Workflow:**
  1. Teacher creates a Class Folder and an Assignment.
  2. Teacher uploads two mandatory **Master Documents**: the **Original Blank Question Paper** and the **Marking Scheme** (supports both typed rubrics and handwritten worked solutions on a copy of the paper).
  3. Teacher links a **Google Drive folder** containing student PDFs named `(student_name).pdf` (e.g., `Chan Tai Man.pdf`).
  4. The app **auto-syncs** the Drive folder whenever the assignment is opened, extracts the student name directly from the filename stem (`Chan Tai Man`), and queues AI marking.
  5. Teacher reviews AI-suggested marks (`✓` / `✗` badges at 40% opacity) and annotates with **Apple Pencil** in a **continuous vertical scrolling canvas** with a top-bar **Prev / Next Student** switcher.
  6. Teacher exports:
     - **Marks CSV (`<Assignment>_scores.csv`)** showing each student's name, total score, per-question marks, and feedback.
     - **Flattened Marked PDFs (`(student_name).pdf`)** written directly back to `<Linked Drive Folder>/Marked/` and/or exported as a `.zip`.

---

## 2. Locked Architectural Decisions

| Area | Decision |
|---|---|
| **Platform** | Native iPadOS 17.0+ (`SwiftUI`, `SwiftData`, `PencilKit`, `PDFKit`, `VisionKit`, `Vision`). |
| **Backend** | **None (100% Standalone On-Device).** Local persistence via `SwiftData` + local file storage in `Documents/`. |
| **Authentication** | `GoogleSignIn-iOS`. Internal Google Workspace OAuth (`ssc.edu.hk` domain check in-app). Incremental/combined scope: `https://www.googleapis.com/auth/drive`. |
| **Drive Sync** | Custom native SwiftUI **Google Drive Folder Picker**. **Auto-syncs** on Assignment open + pull-to-refresh. Deduplicates via `driveFileId` + `md5Checksum`. |
| **Student Identity** | **Filename-driven (`(name).pdf`).** No student roster database required. `Chan Tai Man.pdf` -> `studentName = "Chan Tai Man"`. Marked output -> `Chan Tai Man.pdf`. |
| **Master Docs** | Mandatory 2-file upload on assignment creation: **1) Blank Question Paper** + **2) Marking Scheme** (typed PDF or handwritten teacher solutions). |
| **Layout Detection** | **Hybrid Mode (`onWorksheet` default with auto-fallback to `separateSheets`):** Uses canonical `(pageIndex, anchorX, anchorY)` from the Blank Paper when students write on the worksheet; falls back to dynamic page/zone detection if page counts differ or teacher toggles *Separate Answer Sheets*. |
| **AI Provider** | Direct `URLSession` client conforming to `AIMarkingProvider`. Uses OpenAI-compatible `/chat/completions` JSON schema/object format with Configurable Base URL, Model Name, and API Key stored in iOS **Keychain** (defaulting to DeepSeek API + local Apple `Vision` OCR text assist). |
| **Canvas UX** | GoodNotes-style Library Grid -> Continuous Vertical Scroll Page Canvas -> Per-page `PKCanvasView` + floating `[✓] [✗]` AI suggestion overlay + Top-bar Prev/Next Student switcher + Floating Reference Drawer (Blank Paper / Marking Scheme). |

---

## 3. System Architecture & Directory Structure

```text
MarkingAssistant/
├── App/
│   ├── MarkingAssistantApp.swift          // SwiftData ModelContainer + GoogleSignIn setup
│   └── AppState.swift                     // Global navigation, active sync & queue status
├── Models/                                // SwiftData @Model definitions
│   ├── ClassFolder.swift
│   ├── Assignment.swift
│   ├── QuestionSpec.swift
│   ├── Submission.swift
│   ├── SubmissionPage.swift
│   ├── QuestionResult.swift
│   └── MarkingProfile.swift
├── Services/
│   ├── AuthService.swift                  // GoogleSignIn-iOS + token refresh + hd check
│   ├── KeychainService.swift              // Secure storage for AI API Key & endpoint config
│   ├── GoogleDriveService.swift           // Drive REST v3: list folders, auto-sync PDFs, upload Marked PDFs
│   ├── PDFProcessingService.swift         // PDFKit rasterisation (150-200 DPI JPEG) + flattened PDF export
│   ├── LocalOCRService.swift              // Apple Vision VNRecognizeTextRequest (assists AI with handwriting/math)
│   ├── AIMarkingService.swift             // DeepSeek / OpenAI-compatible multimodal client
│   ├── MarkingQueueActor.swift            // Background Swift Actor (processes 2-3 submissions concurrently)
│   └── CSVExportService.swift             // UTF-8 BOM CSV generator for grades & per-question scores
├── Views/
│   ├── Library/
│   │   ├── LibrarySplitView.swift         // Sidebar + GoodNotes-style Folder/Assignment Grid
│   │   ├── ClassGridView.swift
│   │   ├── AssignmentDetailGridView.swift // Pinned Master Docs row + Student Submissions grid
│   │   ├── NewAssignmentWizardSheet.swift // 3-Step Wizard: Master Docs -> Drive Folder -> Confirm Rubric
│   │   └── DriveFolderPickerSheet.swift   // Native breadcrumb folder browser for Google Drive
│   ├── MarkingCanvas/
│   │   ├── MarkingWorkspaceView.swift     // Top student switcher bar + tool strip + vertical scroll
│   │   ├── VerticalPagesScrollView.swift  // Continuous vertical page stack with zoom support
│   │   ├── PageCompositeView.swift        // Base JPEG + PKCanvasView + AI Suggestion Overlay
│   │   ├── AISuggestionBadgeView.swift    // 40% opacity mark badge with [✓] [✗], drag & tap-to-edit
│   │   └── ReferenceDrawerView.swift      // Floating PiP/Sidebar for Blank Paper & Marking Scheme
│   ├── Profiles/
│   │   └── MarkingProfileEditorView.swift // Markdown editor + live preview + language picker
│   └── Settings/
│       └── SettingsView.swift             // DeepSeek API Key, Base URL, Model Name, Storage cleanup
└── Utilities/
    ├── FileStorageManager.swift           // Manages Documents/Assignments/<UUID>/... paths
    └── CoordinateMapper.swift             // Converts normalized (0..1) anchors <-> view coordinates
```

---

## 4. SwiftData Schema & Local File Layout

### 4.1 Local Filesystem Rules (CRITICAL)
**Never store PDF binaries or high-resolution page JPEGs inside SwiftData fields.** Store only relative paths inside SwiftData and keep binary files on disk:
```text
Documents/
└── Assignments/
    └── <assignmentUUID>/
        ├── master/
        │   ├── blank_paper.pdf
        │   ├── blank_page_0.jpg ...
        │   ├── scheme.pdf
        │   └── scheme_page_0.jpg ...
        ├── submissions/
        │   └── <submissionUUID>/
        │       ├── original.pdf
        │       ├── page_0.jpg ...
        │       └── exported_<studentName>.pdf
        └── exports/
            └── <AssignmentTitle>_scores.csv
```

### 4.2 SwiftData `@Model` Entities

1. **`MarkingProfile`**
   - `id: UUID`, `name: String`, `contentMarkdown: String`
   - `feedbackLanguage: String` (`"en"`, `"zh-Hant"`, `"match_student"`)
   - `updatedAt: Date`

2. **`ClassFolder`**
   - `id: UUID`, `name: String`, `colorHex: String`, `sortOrder: Int`, `createdAt: Date`
   - `@Relationship(deleteRule: .cascade) var assignments: [Assignment]`

3. **`Assignment`**
   - `id: UUID`, `title: String`, `maxTotal: Double`
   - `layoutModeRaw: String` (`"on_worksheet"` | `"separate_sheets"`)
   - `schemeStatusRaw: String` (`"draft"` | `"extracting"` | `"needs_confirmation"` | `"ready"`)
   - `blankPaperRelativePath: String?`, `blankPaperDriveFileId: String?`, `blankPaperPageCount: Int`
   - `schemeRelativePath: String?`, `schemeDriveFileId: String?`
   - `driveSubmissionsFolderId: String?`, `driveSubmissionsFolderName: String?`
   - `driveMarkedFolderId: String?`
   - `lastSyncedAt: Date?`
   - `profile: MarkingProfile?`
   - `@Relationship(deleteRule: .cascade) var questionSpecs: [QuestionSpec]`
   - `@Relationship(deleteRule: .cascade) var submissions: [Submission]`

4. **`QuestionSpec`** (Extracted from Blank Paper + Marking Scheme)
   - `id: UUID`, `sortOrder: Int`
   - `questionRef: String` (e.g., `"1a"`, `"2(b)(i)"`)
   - `blankPageIndex: Int` (0-based page on the Blank Paper)
   - `anchorX: Double`, `anchorY: Double` (Normalized `0.0...1.0` coordinates on Blank Paper)
   - `questionText: String`
   - `markingCriteria: String` (e.g., `"1M for substitution, 1A for 9.8 m/s^2"`)
   - `modelAnswer: String`
   - `maxMark: Double`

5. **`Submission`**
   - `id: UUID`
   - `studentName: String` (Derived from filename stem: `"Chan Tai Man.pdf"` -> `"Chan Tai Man"`)
   - `originalFilename: String`
   - `driveFileId: String?`, `driveMd5Checksum: String?`, `driveModifiedTime: Date?`
   - `localPdfRelativePath: String`
   - `statusRaw: String` (`"queued"` | `"marking"` | `"needs_review"` | `"reviewed"` | `"exported"` | `"failed"`)
   - `errorMessage: String?`
   - `totalAIMark: Double`, `totalFinalMark: Double`
   - `overallComment: String`
   - `lastOpenedPageIndex: Int`
   - `@Relationship(deleteRule: .cascade) var pages: [SubmissionPage]`
   - `@Relationship(deleteRule: .cascade) var results: [QuestionResult]`

6. **`SubmissionPage`**
   - `id: UUID`, `pageIndex: Int`
   - `imageRelativePath: String`
   - `@Attribute(.externalStorage) var pkDrawingData: Data?` (Serialized `PKDrawing`)
   - `width: Double`, `height: Double`

7. **`QuestionResult`**
   - `id: UUID`, `questionRef: String`, `questionSpecId: UUID?`
   - `pageIndex: Int`
   - `anchorX: Double`, `anchorY: Double` (Normalized `0.0...1.0`, draggable by teacher)
   - `aiMark: Double`, `maxMark: Double`, `aiFeedback: String`
   - `confidenceRaw: String` (`"high"` | `"medium"` | `"low"`)
   - `stateRaw: String` (`"suggested"` | `"confirmed"` | `"rejected"`)
   - `finalMark: Double`, `teacherFeedback: String`

---

## 5. Detailed Feature Specifications

### 5.1 Google Sign-In & Drive Auto-Sync (`GoogleDriveService`)
1. **Authentication:**
   - Sign in via `GIDSignIn.sharedInstance.signIn(withPresenting:)`.
   - Verify `user.profile?.email` ends with `@ssc.edu.hk` (or matches configured owner email in `Settings`).
   - Request additional scope `https://www.googleapis.com/auth/drive` when opening the Drive Picker or syncing.
   - Always call `try await user.refreshTokensIfNeeded()` before making Drive REST requests.
2. **Native Drive Folder Picker (`DriveFolderPickerSheet`):**
   - Queries `GET https://www.googleapis.com/drive/v3/files` with `q = "'<parentId>' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false"`.
   - Supports navigating into subfolders, breadcrumb back-navigation, a `"Shared with me"` toggle, and a search bar.
   - Tapping **"Use This Folder"** binds `driveSubmissionsFolderId` and `driveSubmissionsFolderName` to the `Assignment`.
3. **Auto-Sync Logic (Triggered on Assignment `onAppear` + Pull-to-Refresh):**
   - Queries PDFs inside `driveSubmissionsFolderId`:
     `q = "'<folderId>' in parents and mimeType = 'application/pdf' and trashed = false"`
     `fields = "files(id, name, md5Checksum, modifiedTime)"`
   - **Master Doc Exclusion:** Skip any file whose `id` matches `assignment.blankPaperDriveFileId` or `assignment.schemeDriveFileId`, or whose filename contains `"blank"` / `"marking_scheme"` (case-insensitive).
   - **Student Name Extraction:**
     `let studentName = (file.name as NSString).deletingPathExtension`
   - **Diff & Sync:**
     - If `driveFileId` does not exist in `assignment.submissions`: download PDF (`alt=media`), rasterise pages via `PDFProcessingService` (150–200 DPI JPEG, max long edge 1600px), create `Submission` (`status = .queued`), and notify `MarkingQueueActor`.
     - If `driveFileId` exists and `md5Checksum` is unchanged: do nothing.
     - If `driveFileId` exists and `md5Checksum` changed: re-download, update pages, reset unconfirmed AI results, and re-queue.

---

### 5.2 AI Pipeline (`AIMarkingService` + `LocalOCRService`)

#### Configurable Provider Settings (Keychain-backed)
- `baseURL`: Default `https://api.deepseek.com/v1` (user-editable in Settings to support DeepSeek Vision endpoints, OpenRouter, or compatible endpoints).
- `modelName`: Default `deepseek-chat` / `deepseek-vl2` (editable in Settings).
- `apiKey`: Stored in iOS Keychain.
- **Hybrid Vision + Apple Vision OCR Assist:**
  - Before calling the LLM, run Apple's on-device `VNRecognizeTextRequest` (`.accurate`, languages `["en-US", "zh-Hant"]`) on each page image to extract structured text blocks with normalized bounding boxes `(x, y, w, h)`.
  - Send **both** the base64 JPEG page images (`image_url`) **and** the Apple Vision OCR layout map in the prompt. This guarantees that even if the user points the app at a text-only DeepSeek model (`deepseek-chat` / `deepseek-reasoner`) or a vision model, the model has exact page text and coordinates!
  - If the chosen model rejects `image_url` blocks with HTTP 400, automatically retry with the structured OCR + coordinate map payload so testing never breaks.

#### Job 1: `normaliseScheme(assignment:)`
- **Inputs:** Blank Paper pages (images + OCR map) + Marking Scheme pages (images + OCR map; supports both typed schemes and handwritten solutions written on a blank paper copy).
- **Prompt Goal:** Align every question on the Blank Paper with its criteria and model answer in the Marking Scheme.
- **Strict JSON Output Schema:**
```json
{
  "questions": [
    {
      "question_ref": "1(a)",
      "blank_page_index": 0,
      "anchor_x": 0.78,
      "anchor_y": 0.32,
      "question_text": "Calculate the acceleration of the block.",
      "marking_criteria": "1M for F = ma substitution; 1A for 2.5 m/s^2 with units.",
      "model_answer": "a = 10 / 4 = 2.5 m/s^2",
      "max_mark": 2.0
    }
  ]
}
```
- **Teacher Confirmation Step:** After extraction, present `RubricConfirmationSheet` where the teacher can edit any `questionRef`, `maxMark`, or `markingCriteria` and tap **"Confirm Rubric & Start Marking"** (`schemeStatus = .ready`).

#### Job 2: `markSubmission(submission:)` (Managed by `MarkingQueueActor`)
- **Concurrency:** Process up to 2 submissions concurrently (`TaskGroup`). Keep `UIApplication.shared.isIdleTimerDisabled = true` while queue is active.
- **Prompt Structure (Ordered for Prefix Cache Hits):**
  1. `System`: Role, JSON schema enforcement, guardrails.
  2. `User (Cached Prefix)`: Marking Profile Markdown + Teacher Preferences + Feedback Language rule + Confirmed `QuestionSpec[]` JSON.
  3. `User (Student Payload)`: Student's page images + OCR coordinate map + layout mode instruction (`on_worksheet` vs `separate_sheets`).
- **Strict JSON Output Schema:**
```json
{
  "questions": [
    {
      "question_ref": "1(a)",
      "page_index": 0,
      "anchor_x": 0.78,
      "anchor_y": 0.32,
      "awarded_mark": 1.0,
      "max_mark": 2.0,
      "feedback": "Correct F=ma method (1M), arithmetic slip in final line (0A).",
      "confidence": "high"
    }
  ],
  "overall_comment": "Good understanding of Newton's laws; check final units."
}
```

---

### 5.3 GoodNotes-Style Marking Canvas (`MarkingWorkspaceView`)

1. **Top Toolbar:**
   - Back to Assignment Grid (`< Assignment`).
   - **Student Switcher Pill:** `[ ◀ Prev ]  Chan Tai Man (3 of 28) · Score: 24 / 35  [ Next ▶ ]`
   - **PencilKit Tool Strip:** Red Pen (`#E53935`), Blue Pen, Yellow Highlighter, Eraser, Lasso, Undo, Redo.
   - **AI Actions:** `"✓ Confirm All High-Confidence"` button + `"Reference Drawer"` toggle (shows Blank Paper / Marking Scheme side-by-side).
2. **Continuous Vertical Page Stack (`VerticalPagesScrollView`):**
   - Renders all `SubmissionPage`s in a vertical `LazyVStack` / custom zoomable `UIScrollView` container.
   - Each page renders:
     - **Layer 1:** Rasterised student page JPEG.
     - **Layer 2:** `PKCanvasView` (transparent background, `drawingPolicy = .pencilOnly` with finger scroll, auto-saves `PKDrawing.dataRepresentation()` on stroke end).
     - **Layer 3:** `AISuggestionBadgeView` positioned at `(anchorX * pageWidth, anchorY * pageHeight)`.
3. **Interactive Suggestion Badges (`AISuggestionBadgeView`):**
   - **State = `.suggested`:** Drawn at **45% opacity** with a subtle purple/red border, showing `✓/✗ icon`, `aiMark / maxMark`, `aiFeedback`, and two compact action buttons: **`[✓]`** and **`[✗]`**.
   - **Tap `[✓]`:** State becomes `.confirmed`, `finalMark = aiMark`, `teacherFeedback = aiFeedback`, badge transitions to **100% opacity red-pen style**, `[✓]/[✗]` buttons hide, and student's total score updates immediately.
   - **Tap `[✗]`:** State becomes `.rejected`, `finalMark = 0` (or opens quick number keypad / lets teacher write score with Apple Pencil).
   - **Tap Badge Body:** Opens popover to edit numeric `finalMark` (`+0.5` stepper or keypad) and `teacherFeedback` text, then auto-confirms.
   - **Drag Gesture:** Updates `(anchorX, anchorY)` in normalized `0...1` coordinates.
   - When all `QuestionResult`s on a submission are `.confirmed` or `.rejected`, automatically set `submission.status = .reviewed`.

---

### 5.4 Exports: Marks CSV & Flattened PDFs

#### 1. Marks CSV Export (`CSVExportService`)
- File name: `<ClassName>_<AssignmentTitle>_scores.csv`
- Encoding: **UTF-8 with BOM (`\u{FEFF}`)** so Excel on macOS/Windows/iPad renders Traditional Chinese characters properly.
- Columns:
  `Student Name,Status,Total Score,Max Score,Percentage,<Q1Ref> (<Q1Max>),<Q2Ref> (<Q2Max>),...,Overall Comment`
- Row values:
  - `Student Name`: `submission.studentName` (i.e., `<name>` from `<name>.pdf`).
  - `Total Score`: `submission.totalFinalMark` (formatted cleanly, e.g. `28` or `28.5`).
- Actions: Share via iPadOS `ShareLink` / `UIActivityViewController` **and** optionally upload to `<Linked Drive Folder>/Marked/`.

#### 2. Flattened Marked PDF Export (`PDFProcessingService`)
- For each reviewed `Submission`, create a `UIGraphicsPDFRenderer` document matching the original page dimensions:
  1. Draw original PDF page (or high-res page image).
  2. Draw `PKDrawing.image(from: pageBounds, scale: 2.0)` on top.
  3. Draw all **confirmed** `QuestionResult` badges in crisp red-pen style (`#D32F2F`) at `(anchorX, anchorY)`, plus a summary score box (`Total: 28 / 35`) at the top-right of Page 1.
- Save locally as **`<studentName>.pdf`** (e.g., `Chan Tai Man.pdf`).
- **Write-Back to Google Drive:**
  - Ensure subfolder `Marked` exists inside `driveSubmissionsFolderId` (create via Drive API if missing, store `driveMarkedFolderId`).
  - Upload/overwrite `<studentName>.pdf` inside `Marked/`.
- **Download All (.zip):** Bundle all marked `<studentName>.pdf` files + `<Assignment>_scores.csv` into a single archive and present the iPadOS Share Sheet.

---

## 6. Implementation Milestones (Step-by-Step Build Order for Agent)

- **Step 1 — Project & SwiftData Core:** Set up Xcode project (iPadOS 17+), create all SwiftData `@Model` classes, `FileStorageManager`, and `KeychainService`.
- **Step 2 — GoodNotes Library & Profile UI:** Build `LibrarySplitView`, `ClassGridView`, `MarkingProfileEditorView`, and `SettingsView` (API key, Base URL, Model configuration).
- **Step 3 — PDF & OCR Engine:** Implement `PDFProcessingService` (PDF -> page JPEGs + flattened PDF export) and `LocalOCRService` (`VNRecognizeTextRequest` text + bounding box extractor).
- **Step 4 — Google Auth & Drive Folder Sync:** Implement `AuthService`, `GoogleDriveService`, `DriveFolderPickerSheet`, and the `(name).pdf` auto-sync pipeline.
- **Step 5 — New Assignment Wizard & AI Services:** Build `NewAssignmentWizardSheet` (Blank Paper + Marking Scheme upload), `AIMarkingService` (`normaliseScheme` + `markSubmission`), `RubricConfirmationSheet`, and `MarkingQueueActor`.
- **Step 6 — Continuous Vertical PencilKit Canvas:** Build `MarkingWorkspaceView`, `VerticalPagesScrollView`, `PageCompositeView` (`PKCanvasView` + `AISuggestionBadgeView`), `ReferenceDrawerView`, and Prev/Next student navigation.
- **Step 7 — CSV & Drive Export Pipeline:** Implement `CSVExportService`, batch PDF flattening, Drive `/Marked` folder upload, and `.zip` share sheet export.

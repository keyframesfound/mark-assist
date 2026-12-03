# mark-assist — MarkingAssistant

An offline-capable, standalone GoodNotes-style iPad app for teachers and tutors that marks
students' handwritten homework with AI assistance. Everything runs locally on the iPad:
SwiftData for persistence, local file storage for papers, Google Drive for sync, and a
Google Gemini for marking.

The full product plan lives in [`plan.md`](plan.md).

## The teacher's flow

1. Upload to your Google Drive: one PDF per student (named after the student), plus the
   **marking scheme** and the **blank version**.
2. In the app: **Add Work** → sign in → pick the student-work folder → **Next** → pick the
   marking scheme and blank version from Drive → details → **Create**.
3. Everything imports by itself (download → rasterise → OCR), the rubric is extracted
   automatically, and marking starts immediately — **Pause** flips the banner to
   **Resume** straight away (papers already in flight finish, no new ones start), and
   **Refresh** re-syncs with Drive (papers and master documents) and continues the pipeline.
4. When the AI marker finishes, open each student's paper. Every question's **score box**
   sits in the page margin holding the AI's figure in **red** — a proposal, not a mark.
   The teacher settles a question by **writing their own number in that box with the
   Pencil**: same number, or a different one, it wins outright and the box turns **green**.
   Ink anywhere else on the page is ordinary annotation; ticks and crosses are drafting and
   never change a mark, and erasing the written digit returns the box to the AI's proposal.
   Drop **bookmarks** too — draggable amber rectangles flagging areas to revisit (good wrong
   answers, model answers, …). The assignment screen and the canvas's **Highlights** tab
   both list every bookmark with the reason it was flagged.
5. Nothing counts until it is written: a red figure is not in the total and is never printed
   on the exported PDF.
6. Marking order is chosen when the assignment is created: **whole paper** (Previous/Next
   Student) or **question by question** (Previous/Next Question). In question mode one
   screen holds every student's page for the current question, stacked top to bottom and
   labelled with the student; only that question's mark is drawn, so next/previous walks
   the class through 1(a), then 1(b), and so on. The papers stay separate either way —
   each student always exports as their own PDF.
7. Class folders can be removed by holding one on the Documents shelf or in the sidebar
   (the confirmation spells out that its assignments go with it; the Drive files are left
   alone). The wizard's **Max Total** is a typed number rather than a stepper.
8. Written marks and the teacher's ink are flattened into each student's PDF and pushed to
   the linked Drive folder's `Marked/` — debounced a couple of seconds after the last edit,
   and replaced in place rather than duplicated. A box still holding the AI's red figure, and
   every review highlight, is never drawn on the PDF.

## Chinese papers

Set **Paper language** when creating an assignment (English / 繁體中文 / 简体中文). It is the
language the paper is *printed and answered in*, and it changes four things:

- **Reading.** OCR asks Vision for `zh-Hant` or `zh-Hans` — never both, they compete for the
  same characters — with `en-US` as the fallback, and the marking prompt is told the script
  so Chinese handwriting is read as Chinese rather than garbled Latin.
- **The rubric.** Marks printed as 「(2分)」「2 分」 parse like "(2 marks)"; `question_text` and
  `marking_criteria` stay verbatim (得分點 numbering included) instead of being translated.
  Each row is declared **multiple choice** (lettered options A–E, full-width accepted) or
  **short answer**, with the scheme's key stored as a single letter — 「答案：C」,
  「正確答案為 B」 and 「選 D」 all become `C`, `B`, `D`.
- **The mark.** A multiple-choice row is compared letter-against-key from the page transcript:
  exactly full marks or zero, never a method mark, and the model's own guess is discarded.
  Short answers are marked point by point against the 得分點, accepting 繁/簡 equivalents,
  synonyms, and Chinese or Arabic numerals.
- **The feedback.** Feedback defaults to the paper's language, and can be overridden per
  assignment; an English marking profile no longer silently gives a Chinese paper English
  comments. The deterministic multiple-choice line follows the same setting.

The rubric confirmation sheet shows the detected kind and key for every row, so a misread can
be corrected before marking starts.

## Build & run

Requirements: Xcode 15+, [xcodegen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate
xcodebuild -project MarkingAssistant.xcodeproj -scheme MarkingAssistant \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)' build
```

Or open `MarkingAssistant.xcodeproj` in Xcode and press ⌘R on an iPad simulator.

### Demo/testing launch arguments

| Argument | Effect |
| --- | --- |
| `-seedDemoData` | Seeds two classes, three assignments, eight students, favorites, and bookmarks |
| `-loadSampleDocs` | Runs bundled sample PDFs through the real import pipeline (copy → rasterise → OCR) |
| `-skipDemoOCR` | Skips OCR during demo loading (fast canvas testing) |
| `-mockMarking` | Deterministic offline AI provider (1.5s simulated latency) |
| `-mockDrive` | In-memory Google Drive stand-in + instant mock sign-in (offline wizard) |
| `-exportAfterLoad` | Exercises the CSV/PDF/ZIP export pipeline at launch |
| `-questionModeDemo` | Seeds HW 3 in question-by-question mode (whole-class stack) |

Example: fully offline end-to-end demo:

```sh
xcrun simctl launch <UDID> hk.edu.ssc.markassist \
  -seedDemoData -mockDrive -mockMarking
```

### UI tests

```sh
xcodebuild test -project MarkingAssistant.xcodeproj -scheme MarkingAssistant \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)'
```

`UITests/LibraryFlowUITests.swift` walks the Goodnotes shell → canvas review (accept,
bookmarks) → pause/resume queue → export → the full mock-Drive Add Work flow, capturing
named screenshots as test attachments. The live-API test (`testLiveMarkingPipeline`) is
gated behind the separate `MarkingAssistantLive` scheme (`MA_LIVE=1`) so the default
scheme never spends tokens.

## Architecture

```
MarkingAssistant/
├── App/                  Entry point + Google sign-in URL handling (forced-dark root)
├── Models/               SwiftData @Model entities (Assignment, Submission, QuestionResult,
│                         BookmarkRect, …)
├── Services/
│   ├── FileStorageManager      Documents/Assignments/<uuid>/ layout
│   ├── PDFProcessingService    Rasterisation + flattened PDF rendering
│   ├── LocalOCRService         Apple Vision OCR (per-paper scripts: en / zh-Hant / zh-Hans)
│   ├── AssignmentDocumentLoader  Master-doc import (file URL or raw Drive bytes)
│   ├── AssignmentImportPipeline  Drive-first flow: download → sync → rubric → auto-mark;
│   │                             also the Refresh (md5 delta re-import + resume)
│   ├── AIMarkingService        OpenAI-compatible client + mock provider
│   ├── MarkingQueueActor       Actor queue, 2 concurrent, pause/resume
│   ├── MarkingQueueMonitor     UI-facing queue phase (start/pause/resume + progress)
│   ├── GoogleDriveService      Drive REST v3: browse/sync/write-back (mock-routable)
│   ├── MockDriveService        In-memory Drive for `-mockDrive` tests/demos
│   ├── AuthService             Google sign-in (mock path under `-mockDrive`)
│   ├── CSVExportService        UTF-8 BOM CSV
│   ├── ZipWriter               Store-only ZIP (dependency-free)
│   ├── MarkedPDFSyncService    Debounced upload of the flattened paper to
│   │                           Drive `Marked/` after each decision or ink change
│   └── ExportService           Marked-PDF rendering + bundling
├── Views/
│   ├── Library/          Shell (sidebar + Documents/Favorites grids),
│   │                     Drive-first wizard, Drive folder/file pickers, assignment detail
│   ├── MarkingCanvas/    Vertical page stack (per paper or per question),
│   │                     PencilKit canvas, AI ghost-ink badges, bookmark
│   │                     overlays + UIKit drag surface
│   ├── Profiles/         Markdown marking profiles
│   ├── Settings/         AI provider + Google + storage
│   └── Components/       Design system tokens + shared components
└── Utilities/            Formatting + demo data
```

## Design language — warm paper + navy (2026-11 guidelines)

Light-only theme locked at the root (`.preferredColorScheme(.light)`), built from the
approved mockup ramp in `MAColor` (`Views/Components/DesignSystem.swift`): warm paper
surfaces (`#FAF9F7` bg, white cards, `#F4F3F1`–`#E3E2E0` container ramp), deep navy
primary `#13295D`, and a deep-red ink family. Typography is bundled Google fonts —
**Manrope** (headlines + score numerals) and **Plus Jakarta Sans** (body/labels/captions)
via `MAType` tokens and `UIAppFonts`. Color on the paper still carries meaning:

- **Red score in the box** = the AI's proposal, not counted and never exported.
- **Green score in the box** = the teacher wrote their own mark; it wins outright.
- **Deep-red pen ink** (`#7D201D`, the tertiary family) = the teacher's ink
  (ink tools, `AccentColor` asset, PDF export ink).
- **Navy dashed frames on light-blue fills** (`MABookmark`) = review bookmarks.
- **Navy primary** = actions (New, Resume, banner controls) with soft navy-tinted shadows
  (`MAShadow`, `rgba(44,64,117,…)`).

Motion: critically damped springs (`response 0.3–0.4s, damping 1.0`) everywhere; slight
bounce (`0.85`) only where a gesture carried momentum; reduced-motion swaps springs for
cross-fades. Canvas: pencil-only drawing on hardware (finger scrolls pages); the simulator
accepts mouse input. Pinch to zoom, double-tap to reset, native momentum scrolling.

## Google Drive configuration

Sign-in uses `GoogleSignIn-iOS` (SPM). To enable it, drop a `GoogleService-Info.plist`
(with `CLIENT_ID`) into `MarkingAssistant/Support/` and register the reversed client ID as
a URL scheme via `scripts/sync-google-scheme.sh` (wired as the xcodegen `preGenCommand`).
Scopes: `drive.readonly` + `drive.file` (least privilege). Without the plist the app runs
fully local and Drive features show a graceful "not configured" state.

## AI provider configuration

Open **Settings → AI Provider** and paste your own API key for the selected connection.
The default connection is the Sayo AI Gateway at `https://sayo-ai-gateway.vercel.app/v1`.
It uses `google/gemini-3.8-flash` by default and offers `google/gemini-2.5-flash` as
a lower-cost option. Connect directly to Google for Gemini 3.8 Flash or 3.5 Flash-Lite.
Keys are stored in the iPad’s Keychain. The app asks for consent for each gateway address
before sending papers. Test Connection sends a short sample prompt to the selected model.
If you used a custom endpoint in an earlier version, enter its key again to link it to
that gateway address.

In **Full Paper → Edit Boxes**, preview the page, drag boxes in **Move** mode, or
select boxes in **Group** mode. **Save for Class** applies the layout to every
student in the assignment and to marked PDFs. **Reset Page** restores automatic
placement and grouping. Only crowded multiple-choice runs are grouped automatically.

## TestFlight release

One command builds a signed App Store `.ipa`:

```bash
./scripts/testflight.sh --build 6     # archive + export only
./scripts/testflight.sh --build 6 --upload   # also validate + upload
```

`--build` sets `CFBundleVersion`; omit it and the script uses a UTC timestamp
(`YYYYMMDDHHMM`), which is always increasing. `CFBundleShortVersionString` stays `1.0`.

Both values come from build settings (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`
in `project.yml`), not from `Info.plist`, so no source file needs editing per release.

### Uploading

TestFlight rejects a reused build number, so always bump `--build`.

- **Xcode Organizer** — no App Store Connect role needed:
  `xcodebuild ... archive` without `-archivePath` stages into
  `~/Library/Developer/Xcode/Archives/`, then Window → Organizer → Distribute App →
  App Store Connect → Upload.
- **`--upload`** — needs an Admin/Account-Holder App Store Connect API key at
  `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`, plus `ASC_KEY_ID` and
  `ASC_ISSUER_ID` exported.

### What TestFlight actually requires

- **Internal testers** — must be members of the App Store Connect team (up to 100,
  any role). No Beta App Review, no screenshots, no metadata, no privacy policy.
- **External testers** — Beta App Review plus Test Information and a build description.

Deployment target is iOS 17.0 and `TARGETED_DEVICE_FAMILY` is `2`, so the build is
**iPad-only**; iPhone testers cannot install it. Builds expire after 90 days.

`Info.plist` sets `ITSAppUsesNonExemptEncryption` to `false`, so uploads skip the export
compliance prompt.

### Before a public App Store submission (not needed for TestFlight)

- Keep the App Privacy declaration and `MarkingAssistant/Support/PrivacyInfo.xcprivacy`
  aligned with the data sent to Google Gemini.

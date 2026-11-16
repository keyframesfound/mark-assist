# Full UI Revamp — New "Warm Paper / Navy" Design Language

## Context

The app currently uses an adaptive "Goodnotes-light" theme (accent blue `#3478F6`, SF system fonts, violet AI ink, amber bookmark ink, red `#C62828` pen). The user supplied three new HTML design guidelines (Marking Queue, Bookmarked Work, Grading Viewer mockups) defining a completely different light-only visual language:

- **Palette**: deep navy primary `#13295d`, warm paper surfaces (`#faf9f7` bg, white cards, `#f4f3f1–#e3e2e0` container ramp), deep-red ink family (`#7d201d`/`#5d080a`), light-blue chips `#d9e3f7`, navy-tinted soft shadows `rgba(44,64,117,…)`
- **Type**: Manrope headlines (600/700), Plus Jakarta Sans body/labels/captions, 10-step scale (headline-xl 40 → caption 11)
- **Shapes**: cards radius 12 (`xl`), floating chrome 16, pills/capsules; hairline `outline-variant #c5c6d1`
- **Components**: primaryContainer marking-progress banner (progress bar in surfaceTint `#495c93`, white Pause button), pill filter chips, queue cards with score pills, dashed navy bookmark selection frames on `secondary-container/20`, glassy bottom tool rail with `secondary-container` selected tools

User decisions: **light-only** (no dark variants), **bundle real Google fonts**, **AI ink becomes navy** (violet is retired).

**Scope: visual restyle of every screen. No new features** (no AirPlay/audio-notes/grading-pace/bottom tab bar — we keep the custom iPad sidebar shell and all existing flows, identifiers, and behavior).

## Stage 0 — Fonts

- Download OFL TTFs (static weights) into new `MarkingAssistant/Resources/Fonts/`: `Manrope-SemiBold/-Bold`, `PlusJakartaSans-Regular/-Medium/-SemiBold/-Bold` (try `https://gwfh.mranftl.com/api/fonts/...?formats=ttf`; fallback: raw google/fonts GitHub). `project.yml` sources the whole `MarkingAssistant/` folder, so files bundle automatically.
- Add `UIAppFonts` array to `MarkingAssistant/Support/Info.plist` (static plist, `GENERATE_INFOPLIST_FILE NO`).
- If download impossible: fall back to SF Pro at the same scale (same tokens, system font) and note it.

## Stage 1 — DesignSystem rewrite (`Views/Components/DesignSystem.swift`)

Replace `GNSurface` adaptive tokens with a fixed light-only token set (keep `MASpring`, `MAHaptic`, `PressableButtonStyle`, `Color(hex:)`, `MAClassPalette` untouched):

- `MAColor`: full mockup ramp — `primary #13295d / onPrimary / primaryContainer #2c4075 / onPrimaryContainer #9aadea`; `secondary #555f6f / secondaryContainer #d9e3f7 / onSecondaryContainer / secondaryFixed #d9e3f7 / onSecondaryFixed #121c2a / secondaryFixedDim #bdc7da`; `tertiary #5d080a / tertiaryContainer #7d201d / onTertiaryContainer #ff8f85 / tertiaryFixed #ffdad6 / onTertiaryFixedVariant #832521`; `surface #faf9f7`, container ramp `lowest #ffffff / low #f4f3f1 / container #efeeec / high #e9e8e6 / highest #e3e2e0`; `onSurface #1a1c1b / onSurfaceVariant #44464f / outline #757680 / outlineVariant #c5c6d1 / hairline`; `surfaceTint #495c93`; `error #ba1a1a / errorContainer #ffdad6 / onErrorContainer #93000a`; inverse `#2f3130/#f1f1ef`
- Semantic inks repointed: `MAInk.pen` → `#7d201d` (via updated `AccentColor` asset), `MAInk.ai` → `MAColor.primary`, `MABookmark.ink` → `MAColor.primary`
- `MAType` font tokens: `headlineLG/MD/SM` (Manrope SemiBold 32/22/18), `bodyLG/MD/SM` (PJS 17/15/13), `labelMD/SM` (PJS SemiBold 14/12), `caption` (PJS Medium 11), `score` (Manrope Bold)
- `MASpace` (4/8/16/24/32/48), `MARadius` (4/8/12/16); `GNShadow` → navy-tinted `card / floating / paper` variants per mockup shadow specs
- `MarkingAssistantApp.swift`: add `.preferredColorScheme(.light)`

Then a mechanical sweep across all views: `GNSurface.accentBlue→MAColor.primary`, `card→surfaceLowest`, `canvas→surfaceLow` (workspace) / `surface` (library bg), `sidebar→surfaceLow`, `hairline→MAColor.hairline`; replace remaining `.systemGray*`/`.tertiaryLabel`/`.quaternarySystemFill`/`.green|.orange|.teal` literals with tokens (inventory of ~20 files with counts already mapped).

## Stage 2 — Typography sweep

Apply `MAType` tokens to every text style (nav titles, section headers, card titles/subtitles, chips, captions, sheet forms). Score numerals: `.fontDesign(.rounded)` → Manrope Bold (`MAType.score`).

## Stage 3 — Library surfaces (mockup: Queue + Bookmarks screens)

- **Shell** (`LibrarySplitView`): sidebar `surfaceLow`, navy brand mark, selected row `secondaryContainer/50` + primary icon, `outlineVariant` divider. Keep 260pt structure/auto-hide.
- **DocumentsHome/ClassGrid**: bg `surface`; "New"/"Add Work" → navy capsule + `rgba(19,41,93,.2)` shadow; `GNFolderCard` recolor (peeking papers → `surfaceHigh`); card titles → Manrope; favorite star → primary.
- **AssignmentDetailGridView** (maps to the mockup Queue screen): marking control strip → **primaryContainer banner** (headline in `onPrimary`, status chip glassy, progress bar track `onPrimaryContainer/25` + `surfaceTint` fill, Pause = `surface` bg + primary text, Resume/Start = `surfaceLowest/20` glass + onPrimary, per mockup); `MasterDocCard` → Drive-sync-card look (icon tile in `secondaryContainer`); **submission cards** → mockup queue cards (white r12, thumbnail, `labelMD` name, palette-mapped StatusChip, score pill `secondaryFixedDim/40` + `onSecondaryFixed` bold, "N auto-marks ready for review" caption + primary `Review ›` row); **add a small pill filter row** (All / Needs review / Marking / Queued) filtering the grid — the one UI-only addition; bookmark section rows → mockup bookmark-card anatomy (snippet card + `surfaceContainer/60` annotation strip + `secondaryContainer` chips).
- **StatusChip** remap: queued `container/onSurfaceVariant` · marking `secondaryFixed/onSecondaryFixed` (pulse) · needsReview `tertiaryFixed/onTertiaryFixedVariant` · reviewed `secondaryContainer/primary` · exported `surfaceHigh/surfaceTint` · failed `errorContainer/onErrorContainer`.
- **EmptyStateView, AIComponents** (loader/thinking row/progress default tint → primary), **Settings/Profiles** icon tiles → `secondaryContainer`; **all sheets** (wizard, Drive pickers, rubric, class, editor): `surface` bg, white r12 cards + `outlineVariant/30` hairline, navy step indicator/picked borders/crumbs, PDF icons → tertiary red family.

## Stage 4 — Workspace (mockup: Grading Viewer)

- `MarkingWorkspaceView`: student switcher + score pill → `surfaceLowest/95` glass capsules with `outlineVariant` strokes, Manrope text, score in `primary`; `confirmAllMenu` → navy gradient capsule.
- `MarkingToolBar`: glass capsule `surfaceLowest/95`; selected tool = `secondaryContainer/70` bg + primary ring/icon (mockup rail); bookmark tool active = navy; pager/zoom chips restyled; undo/redo `onSurfaceVariant`.
- `AISuggestionBadgeView`: ghost ink + decision strip + bubble → navy/primary family (Next chip `primary/10` bg); reject chip `outline` on `outlineVariant`; Accept stays pen-red.
- `BookmarkOverlayView` + `CaptureLayer` in `PageCompositeView`: dashed **primary** 1.6pt `[6,4]` frame on `secondaryContainer/20` fill, navy knobs with white rings, navy delete chip (mockup selection frame).
- `PageCompositeView` page cards: white, r12, navy-tinted paper shadow; `PageZoomScroller` hardcoded UIKit bg → `surfaceLow` token.
- `ReferenceDrawerView`: selected segment = navy bg + white text.

## Stage 5 — Ink & assets

- `CanvasToolController` redPen `UIColor` → `#7d201d` (match `MAInk.pen`); keep blue pen + highlighter.
- `ExportService` hardcoded red/gray `UIColor`s → `#7d201d` / `#757680`.
- `AccentColor.colorset` → `#7d201d` (single light value).
- Optional polish: update `tools/make_icon.swift` to navy folio + red ink and regenerate `AppIcon-1024.png`.

## Verification

1. `xcodegen generate`; build for simulator `A8AFB23F-7B34-4384-9E1E-8522EA73D3BE`.
2. `xcrun simctl uninstall` the app first (stale container breaks tests), then run the full default-scheme UI test suite (`MarkingAssistantUITests`, 4 pass / 2 MA_LIVE-skip expected) — all accessibility identifiers and asserted labels preserved.
3. `xcrun simctl io <udid> screenshot` (to file) of Documents, class grid, assignment detail, marking workspace, wizard; check palette/type against the mockup tokens; fix visual nits.
4. Update README design-language section + session memory with the new token names.
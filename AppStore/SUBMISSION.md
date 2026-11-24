# Mark Assist — submission plan

Facts here were read from the build, not from intent. Where something is a
decision only you can make, it is marked **YOU**.

## 1. Distribution — public listing chosen, but Internal OAuth blocks it

Two facts that now conflict:

- The decision was a **public App Store listing**.
- The Google OAuth client is **Internal**: the school's Workspace provisions the
  accounts and Google refuses anyone outside it. Confirmed 2026-11-24.

The app is therefore org-restricted by Google, not by its own code — the
Settings domain check is only a label. A public listing would be an app nobody
outside the school can use, which is the most likely rejection here (2.1, and
4.2's "not useful to a general audience"), and the exact case Apple provides
unlisted distribution for.

**Recommended: Unlisted**, with a normal App Review submission.
- Apple describes unlisted as being for limited audiences, including employees
  and specific organisations, so being single-school is the intended use rather
  than an exception to argue for.
- File the unlisted request (AppStore/UNLISTED-REQUEST.md) around the review
  submission, and say so in Review Notes.
- Custom App is not available: it needs an Apple School Manager organisation.

The alternative is to change the consent screen to **External**, then complete
Google's restricted-scope verification and annual security assessment. That
makes the app usable by any teacher and a public listing honest — but it is
weeks of Google process and it changes what the product is.

Whichever route: the sample class is the reviewer's only way in, because a
school Google account cannot be handed to them. Internal OAuth also means there
is **no Google verification and no CASA assessment** to do — do not switch the
consent screen to External by accident, because that reinstates both.

## 2. Blocking items only you can clear

1. **Privacy Policy URL — live.** https://sites.google.com/ssc.edu.hk/mark-assist
   Verified 2026-11-24: HTTP 200, no redirect to accounts.google.com, and the
   policy text is present. Paste it into App Privacy → Privacy Policy URL. The
   in-app copy does not satisfy that field.
   If it ever needs re-hosting, `AppStore/privacy-policy.html` is the same text as
   one self-contained file, and `AppStore/privacy-policy-google-sites.txt` is the
   paste-ready version for a Sites page.
2. **Screenshots.** Four are in AppStore/screenshots, 2064×2752 — the 13-inch
   iPad size App Store Connect requires. Upload them to the 13-inch slot; the
   11-inch slot is optional and iPhone slots do not apply to an iPad-only app.
3. **Apple Developer Program agreements** must be active, and the app record
   must exist before a build can be attached.

## 2a. Why the first uploads to the new record failed

The upload failed for ~75 minutes with:

    App record with bundle identifier "hk.edu.ssc.markassist" not found on
    App Store Connect...

The record existed and the team was right. The upload authenticates as
`developer@ssc.edu.hk`, and that account had not been granted access to the
new app. App Store Connect scopes visibility per app: the account could see
`Mark Assist - OLD` (set to All Users) and therefore uploaded build 15, but a
newly created record is limited to its creator until User Access is changed.

Two symptoms, one cause:

- `iris/provider/69a6de8f-.../v1/apps?filter[bundleId]=...` returned
  `total: 0` from that account.
- Bypassing the lookup via Xcode Organizer instead made it try to create a
  record, which failed with "you do not have permission to perform requests
  of this type" - that account can upload builds but cannot create apps.

Fix: the app's App Information -> User Access set to All Users (or
`developer@ssc.edu.hk` added with App Manager). Upload then succeeded first
time. Anyone creating a replacement record later will hit this again.

## 3. App Privacy questionnaire

These answers must match `MarkingAssistant/Support/PrivacyInfo.xcprivacy`
exactly. The manifest declares three types; do not tick anything else.

| Data type | Collected | Linked to identity | Used for tracking | Purpose |
|---|---|---|---|---|
| Other User Content (papers, page images, OCR text, rubrics) | yes | yes | no | App Functionality |
| Name (student name from the file name) | yes | yes | no | App Functionality |
| User ID (Google account) | yes | yes | no | App Functionality |

Everything else: **No**. No analytics, no advertising data, no diagnostics, no
location, no contacts, no browsing history, no purchases. No ATT prompt is shown
because nothing is tracked.

## 4. Age rating

4+. No user-generated content feed, no ads, no unrestricted web access, no
user-to-user communication. The teacher supplies the content.

## 5. Export compliance

`ITSAppUsesNonExemptEncryption` is already **false** in Info.plist. Answer
**No** for non-exempt encryption. The app uses only HTTPS via the OS.

## 6. Listing metadata

- Category: **Education** (already set via `LSApplicationCategoryType`).
- Devices: iPad only.
- Version: 1.0. Increment `CURRENT_PROJECT_VERSION` for each upload — builds
  1–14 are consumed.

## 7. Review notes

Paste `AppStore/REVIEW-NOTES.txt` into App Review Information → Notes. It tells
the reviewer how to reach the app without a school account, which is the single
most likely cause of a 2.1 rejection here.

## 8. Guideline 4.8 (login services)

The app signs in only with Google, because Google Drive is where the data lives:
it lists folders, downloads the papers the teacher selects, and writes marked
PDFs back into the same folder. The Google account is the service account, not a
Mark Assist account, so Sign in with Apple cannot be an equivalent option — it
grants no Drive access. That is the argument; put it in Review Notes rather than
assuming the reviewer applies the exemption unaided.

Do not claim the binary enforces the school domain. It does not — the domain
check is a label. The restriction is real but sits in Google: the OAuth client
is Internal, so the school's Workspace controls who can authorise it. Say that,
because it is accurate and it is a second, independent ground for 4.8: an
internal tool for one organisation is not the third-party-login scenario the
guideline is aimed at.

## 9. Guideline 5.1.1(v) (account deletion)

The app does not create accounts. The user signs in with an existing Google
account, can sign out in Settings, and can revoke access at
myaccount.google.com. No in-app account deletion is required. Say this plainly
in Review Notes if asked.

## 10. What changed in this pass

- Privacy manifest completed; system boot time reason added.
- Consent before the first AI transmission, revocable in Settings.
- Privacy Policy, Terms and How Papers Are Marked bundled and reachable in app.
- Per-teacher DeepSeek key in the Keychain; no credential in the binary.
- "Explore a Sample Class" for reviewers and new teachers, offline.

## 11. Known gaps

- The school-domain check is a label, not access control. If you ever want to
  restrict who can use the app, that is a real code change, not a setting.
- No automated test drives Apple Pencil input; Pencil paths are verified on
  device. This does not affect review.
- The UI suite originally passed only on an 11-inch simulator. It now passes on
  both 11-inch and 13-inch. Both causes were in the tests, not the app:
  - openClass demanded a shelf card even when the app was already inside a
    class: openNewtonDetail re-enters it after the Add Work wizard dismisses
    back to the grid. On 11-inch the old generic query matched the hidden shelf
    card in the split view and tapped a no-op, which is what hid the bug. The
    helper is idempotent now.
  - testMarkingCanvasFlow asserted that a finger drag creates a highlight.
    Creating one is Pencil-only — BookmarkCaptureSurface restricts its pan to
    .pencil so a finger keeps scrolling the paper — so a UI test, which can only
    send fingers, can never create one. It passed by accident on 11-inch, where
    the generic query also matched a hidden duplicate overlay. It now asserts
    the real rule: a finger drag creates nothing and opens no note composer.
  Verified on iPad Pro 11-inch (M4) and iPad Air 13-inch (M2).
- No automated test drives Apple Pencil input; Pencil paths are verified on
  device. This does not affect review.
- The UI suite is written for an 11-inch simulator and does not pass on a
  13-inch one. Investigated; the evidence, so nobody repeats the detours:
  - The shelf is present. A hierarchy dump on 13-inch shows
    folderCard-S.4 Physics (A) at launch, and the first assertion in
    testLibraryFlow passes with it.
  - openClass failed because it used
    descendants(matching: .any).matching(identifier:), which did not resolve an
    element that app.buttons["folderCard-..."] finds fine. Switching to the
    direct subscript is the fix; unverified because of the next point.
  - The failure that remains happens after the Favorites -> Documents round
    trip, so the section switch tap can be swallowed mid-transition. Retrying
    the tap when the shelf does not return is the intended fix.
  - testMarkingCanvasFlow's bookmark drag started in the paper header, which is
    not drawable, so it created nothing while the assertion expected a second
    overlay. Anchoring the drag to the seeded overlay's frame is the fix.
  - Verification was abandoned because the freshly created 13-inch simulator
    crashed AccessibilityControlsExtension three times and xcodebuild restarted
    four times mid-run. Try a different device type, or erase and reboot the
    device before trusting a red result.
  None of this affects 1.0. AppStore/screenshots were captured with a separate
  harness (UITests/ScreenshotTests.swift) that taps by identifier.

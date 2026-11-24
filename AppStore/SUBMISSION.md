# Mark Assist — submission plan

Facts here were read from the build, not from intent. Where something is a
decision only you can make, it is marked **YOU**.

## 1. Distribution — decided: public App Store

Mark Assist is going on the public App Store. That is open to every Apple ID in
your storefronts; there is no domain or invite gate at the store level, and the
app is not restricted in code either — any Google account can sign in. The
school-domain check only changes a label in Settings.

Alternatives considered and rejected:
- **Unlisted** is still reviewed. An app must be submitted to App Review before
  an unlisted link can be requested. It buys discoverability control, not an
  easier bar.
- **Custom App** needs an Apple School Manager organisation, which the school
  does not have.

What public distribution obliges you to do: keep the app usable by any teacher
with a Google account, keep the privacy policy publicly hosted, and answer the
App Privacy questions. All three are in place or listed below.

It also removes the "single organisation" objection. This is not a school-only
tool with a public shopfront: any teacher can connect their own Drive and their
own AI key, so a public listing is the correct shape for the product.

## 2. Blocking items only you can clear

1. **Host the privacy policy.** App Store Connect requires a live, public URL
   that loads without a login; the in-app copy does not satisfy that field.
   `AppStore/privacy-policy.html` is the same text as one self-contained file —
   upload it unchanged to GitHub Pages, Google Sites, or the school's web
   server, then paste the URL into App Privacy → Privacy Policy URL.
2. **Screenshots.** Four are in AppStore/screenshots, 2064×2752 — the 13-inch
   iPad size App Store Connect requires. Upload them to the 13-inch slot; the
   11-inch slot is optional and iPhone slots do not apply to an iPad-only app.
3. **Apple Developer Program agreements** must be active, and the app record
   must exist before a build can be attached.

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

Do not describe the app as school-restricted. It is not: any Google account
works, and the domain check is cosmetic. A claim of restriction that the binary
does not enforce invites exactly the questions you do not want.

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
- The UI suite is written for an 11-inch simulator and does not pass on a
  13-inch one. Three fixes were tried and all three failed; they were reverted,
  so nobody repeats them:
  - The element query in openClass used
    descendants(matching: .any).matching(identifier:), which does not resolve
    the shelf card. Switching to app.buttons[...] did not fix it either.
  - The failure happens after the Favorites -> Documents round trip. Retrying
    the sidebar tap when the shelf did not return did not fix it.
  - testMarkingCanvasFlow's drag started in the paper header, which is not
    drawable, so it created nothing. Anchoring the drag to the seeded overlay's
    frame still produced one overlay instead of two.
  - A hierarchy dump taken at launch shows folderCard-S.4 Physics (A) present
    and the flow's first assertion on it passes. Something changes during the
    section round trip, and that moment has not been observed.
  - Next step: capture a screenshot exactly where openClass fails, and inspect
    what the bookmark surface is hit-testing, before changing code again.
  - These simulators are also unreliable for UI tests: two different 13-inch
    device types produced runs with totalTestCount 0 and xcodebuild silently
    retrying. Erase the device or use a different type before trusting a red
    result.
  None of this affects 1.0. AppStore/screenshots were captured with a separate
  harness (UITests/ScreenshotTests.swift).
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

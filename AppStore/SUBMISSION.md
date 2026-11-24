# Mark Assist — submission plan

Facts here were read from the build, not from intent. Where something is a
decision only you can make, it is marked **YOU**.

## 1. Distribution — decide this first

"School use only" is a distribution choice. A public App Store listing is open
to every Apple ID in your storefronts; there is no domain or invite gate at the
store level. The @ssc.edu.hk check stops people after download, not before.

| Route | Who can install | App Review | Notes |
|---|---|---|---|
| Public App Store | anyone | full review | poor fit — most downloaders cannot use it |
| Unlisted | link holders only | still reviewed | same app record, not searchable |
| Custom App (Apple School Manager) | assigned organisations | full review, private listing | best fit for a single school |

**No route avoids App Review.** Apple states that each Custom App, and each
update to it, goes through app review, and that an app must be submitted to App
Review before unlisted distribution can even be requested. Enterprise (in-house)
distribution does bypass review, but it is limited to an organisation's own
employees and is not available for a school's teachers.

**Recommended: Custom App.** Being single-organisation is the point of the route
rather than an exception to it, so the "not useful to the general public"
objection does not arise. It needs an Apple School Manager organisation for the
school and custom-app distribution enabled on your developer account. Confirm
current requirements in App Store Connect — Apple changes these.

**YOU:** which route. Everything below applies to all three: a reviewed app
needs the privacy URL, working review access and realistic screenshots whatever
the listing type. What Custom App removes is the public storefront, not the
review.

## 2. Blocking items only you can clear

1. **Host the privacy policy.** App Store Connect requires a live, public URL.
   Publish `MarkingAssistant/Resources/PrivacyPolicy.md` (GitHub Pages is
   enough) and paste the URL into App Privacy → Privacy Policy URL.
2. **Screenshots.** iPad 13-inch, 2048×2732, at least 3. iPad 11-inch is
   optional. No iPhone shots — the target family is iPad only.
3. **Apple School Manager** if you take the Custom App route.
4. **Apple Developer Program agreements** must be active, and the app record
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

The app signs in only with Google, because Google Drive is the data store: it
reads papers from a folder the teacher picks and writes marked PDFs back into it.
Sign in with Apple cannot grant Drive access, so it is not an equivalent option.
Two independent grounds apply: the app is a client for a specific third-party
service (cloud storage), and it is an education app. Argue this in Review Notes
rather than assuming the reviewer applies it.

Note that @ssc.edu.hk is enforced **client-side** on the ID token; the Google
consent screen is not restricted to the Workspace. Do not claim otherwise.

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

- The @ssc.edu.hk gate is a single hardcoded suffix. Fine for one school; it
  must become per-school configuration before a second school can use the app.
- No automated test drives Apple Pencil input; Pencil paths are verified on
  device. This does not affect review.

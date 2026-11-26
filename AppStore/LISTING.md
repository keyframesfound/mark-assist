# Mark Assist — listing copy and submission order

Paste-ready text for every App Store Connect field, in the order the web UI asks
for them. Character limits are Apple's; each block is within its limit and the
counts were measured, not estimated.

Fields marked **[build]** cannot be completed until a build is attached.

---

## 1. App Information

**Name** (30)

```
Mark Assist
```

**Subtitle** (30)

```
Mark student work on iPad
```

**Privacy Policy URL**

```
https://sites.google.com/ssc.edu.hk/mark-assist
```

**Primary category** — Education (secondary: leave empty)

**Content rights** — "Does not contain third-party content". The app ships no
music, film, text or art it did not create; sample-class pages are generated
fixtures.

**Age rating** — 4+. Answer **None** to every content category, **No** to
user-generated content sharing, **No** to ads, **No** to unrestricted web
access, **No** to user-to-user communication. It is a teacher's tool: the
teacher supplies the content and there is no feed.

---

## 2. Pricing and Availability

**Price** — Free.

**Availability** — Hong Kong only.

Restricting to one storefront is deliberate. It removes three obligations that
have nothing to do with this app:

- **China mainland** — ICP filing plus the AIGC declaration now shown as a
  banner on the app record.
- **EU** — DSA trader status, which asks for address and contact verification.
- **Korea / Brazil** — region-specific disclosure forms.

If the school later needs another storefront, adding one is a settings change,
not a new build.

**App Distribution Methods** — leave as the default public distribution unless
the unlisted request has been approved (see `AppStore/UNLISTED-REQUEST.md`).

---

## 3. App Privacy

Answers are fixed by `MarkingAssistant/Support/PrivacyInfo.xcprivacy`; do not
tick anything beyond these three. "Get started" → answer → **Publish**.

| Data type | Collected | Linked | Tracking | Purpose |
|---|---|---|---|---|
| Other User Content | yes | yes | no | App Functionality |
| Name | yes | yes | no | App Functionality |
| User ID | yes | yes | no | App Functionality |

Everything else — **No**. No analytics, advertising, diagnostics, location,
contacts, browsing history or purchases. No ATT prompt is shown because nothing
is tracked.

---

## 4. Version 1.0 page

**Promotional text** (170)

```
The AI proposes a mark, you write the real one with the Pencil. Papers come from your own Google Drive and go back there. No analytics, no ads, no tracking.
```

**Description** (4000)

```
Mark Assist is an iPad app for teachers who mark handwritten homework.

Papers come from Google Drive. Put one PDF per student in a folder, add the marking scheme and a blank copy, and Mark Assist imports the class, reads the handwriting, and proposes a mark for every question against your scheme.

Every question's score box sits in the page margin. The AI's figure appears in red - a proposal, not a mark. You settle a question by writing your own number in that box with the Pencil: the same number or a different one, your mark wins and the box turns green. Ink anywhere else on the page is ordinary annotation. Ticks and crosses are drafting and never change a mark. Erase the written digit and the box returns to the proposal.

Nothing counts until it is written. A red figure is not in the total and never appears on an exported PDF.

Mark a whole paper at a time, or a single question across the class: in question mode one screen holds every student's page for that question, so 1(a) sits under 1(a) for the whole class.

Flag work with draggable bookmarks - a good wrong answer, a model answer, something to revisit - and find them from the assignment screen or the Highlights tab.

Written marks and your ink are flattened into each student's PDF and written back to a "Marked" folder inside the Drive folder the papers came from. Nothing is uploaded anywhere else.

WHO IT IS FOR

Teachers and tutors marking handwritten work on iPad with a Pencil, in a school that already keeps student work in Google Drive.

ABOUT THE AI

Marking uses a vision service the teacher configures - DeepSeek, Google Gemini, or a custom OpenAI-compatible endpoint - with the teacher's own API key, stored in the iOS Keychain. Provider and model are chosen in Settings, and each provider keeps its own key. Nothing is embedded in the app. The first run asks for consent and states exactly what is sent: page images, recognised text, the student's name and your marking criteria. Consent can be revoked in Settings at any time.

YOUR DATA

Papers, marks and exports stay on the iPad and in your own Google Drive. No analytics, no advertising, no tracking.

Sign-in uses Google because Drive is where the work already lives.
```

**Keywords** (100, comma-separated, no spaces)

```
marking,mark scheme,teacher,homework,grade,rubric,Pencil,PDF,Drive,student,class,education
```

**Support URL**

```
https://sites.google.com/ssc.edu.hk/mark-assist
```

**Marketing URL** — leave empty.

**Screenshots** — `AppStore/screenshots`, four PNGs at 2064 × 2752. Upload to the
**13-inch iPad** slot only. The 11-inch slot is optional; iPhone slots do not
apply to an iPad-only app.

**What's New in This Version** (4000)

```
First release.
```

**Build** — **[build]** select 1.0 (16) once it has finished processing.

---

## 5. App Review Information

**Sign-in required** — leave **unchecked**. The sample class opens without any
account, which is the whole point of it; ticking this box would ask Apple for
credentials that cannot be issued.

**Contact** — first name, last name, phone and email. Use an address someone
actually reads: `developer@ssc.edu.hk`.

**Notes** — paste all of `AppStore/REVIEW-NOTES.txt`.

**Attachment** — none.

---

## 6. Order of operations

1. App Information — subtitle, privacy URL, content rights, age rating.
2. Pricing and Availability — free, Hong Kong only.
3. App Privacy — three types, publish.
4. Version 1.0 — description, keywords, support URL, screenshots, promo text.
5. App Review Information — contact and notes.
6. **[build]** Attach 1.0 (16) as it finishes processing.
7. **[build]** Answer export compliance if prompted — `ITSAppUsesNonExemptEncryption`
   is already `false`, so this is normally skipped entirely.
8. Submit, and keep the submission in "Waiting for Review" rather than pulling
   it back to edit.

Steps 1-5 are safe to do now. Nothing in them depends on the build, and none of
them can block the upload.

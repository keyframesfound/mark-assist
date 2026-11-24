# Unlisted distribution request

Submit at: https://developer.apple.com/contact/request/unlisted-app/

## Before you submit

- The app must be on the App Store or **submitted to App Review**. Apple's
  wording is that the app must be "ready for final distribution and submitted
  to App Review" before the unlisted request can be made.
- The build must be uploaded and attached to a version.
- The privacy policy URL must already be live — the request is about
  distribution, not a substitute for the listing requirements.

## Paste-ready justification

> Mark Assist is an internal marking tool for teachers at a single school. It is
> built for that school only: sign-in uses the school's Google Workspace
> account, and the OAuth client is restricted to internal users, so nobody
> outside the organisation can authorise it.
>
> The app contains no account creation, no public or user-generated content, no
> advertising and no tracking. Because a reviewer cannot obtain a school
> account, a self-contained sample class is built in: it seeds two classes and
> their papers and runs the full marking and review flow offline, so the
> product can be evaluated without credentials.
>
> Unlisted distribution is requested so staff can install the app from a direct
> link without it appearing in App Store search. It is not intended for the
> general public.

## Review Notes — add one line

Add to the top of AppStore/REVIEW-NOTES.txt before submitting:

    Distribution: unlisted. An unlisted distribution request has been submitted
    for this app. It is an internal tool for one school and is not intended for
    public listing.

## The ordering problem

Review runs on the build **before** unlisted approval lands, so the reviewer
judges it as an App Store app. Rejections have been reported while an unlisted
request was still pending. If that happens:

1. Reply in Resolution Center citing the unlisted request and its date.
2. Point at the sample class as the reviewable path.
3. Ask for the rejection to be reconsidered in the context of unlisted
   distribution rather than public listing.

Do not withdraw and resubmit blindly; that restarts the queue without the
context.

## If the request is declined

Unlisted approval is discretionary. The fallback is a genuinely public app:
change the OAuth consent screen to External, complete Google's restricted-scope
verification and security assessment, and remove the internal-only restriction.
That path has no Apple discretion in it, but it takes weeks at Google and turns
the product into a general teacher tool.

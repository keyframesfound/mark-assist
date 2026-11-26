# How Papers Are Marked

This page explains exactly what happens when you mark a paper, so you can decide whether to use it.

## What leaves this iPad

- The page images of each student's paper, rendered from the PDF in your Drive folder.
- The text the app recognised on those pages, and where it sits on the page.
- The student's name, taken from the file name.
- The marking criteria and model answer for each question being marked, and the marking profile notes you wrote, because the model needs them to apply your scheme.

Nothing else is sent. Your students' marks and your confirmation of them stay on this iPad and in your Drive.

## Where it goes

Those pages and text are sent to the AI provider selected in Settings, using your own API key. The app supports DeepSeek (api.deepseek.com), Google Gemini (generativelanguage.googleapis.com), and a custom OpenAI-compatible endpoint. The provider returns proposed marks and short feedback for each question. The app then draws those suggestions next to the questions; a mark is only settled when you confirm it in the score box.

## When it happens

Only when you start a marking run, and only after you have agreed to this in the app. Adding work, cropping pages and reviewing marks make no AI requests. If you remove your API key in Settings, no further requests can be made.

## Turning it off

Open Settings, find AI Provider, and either switch to another provider or tap Remove next to the active provider's key. Marking that needs the AI service will stop; work already marked stays as it is. You can add a key again later.

## What the app does not do

- It does not send anything to the publisher of this app.
- It does not use analytics, advertising or tracking.
- It does not read your contacts, photos, camera or microphone.

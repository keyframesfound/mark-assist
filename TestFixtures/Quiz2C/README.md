# Quiz 2C fixture

Real class material used for app testing.

- `blank.pdf` — the blank quiz (4 pages)
- `marking-scheme.pdf` — the scheme (5 pages)
- `students/*.pdf` — 30 marked scripts

## Using it

1. Build and install the app on the simulator.
2. Run `Scripts/seed-quiz2c.sh [simulator-udid]` to copy the fixture into the
   app's container (the simulator cannot read `~/Downloads`).
3. Launch with `-seedQuiz2C`:

   ```sh
   xcrun simctl launch booted com.markassist.MarkingAssistant -seedQuiz2C
   ```

The app creates a **Quiz 2C** class with a **Science Quiz 2C** assignment in
question-by-question mode, the blank and scheme imported, and all 30 students
rasterised. No Google Drive and no AI calls are needed to exercise the crop
editor and the feed.

From now on, test marking behaviour against this fixture rather than the
synthetic demo papers.

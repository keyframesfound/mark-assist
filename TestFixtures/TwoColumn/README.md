# TwoColumn fixture

A dense, deliberately two-column quiz used to test column handling. Generated,
not scanned: `tools/make_two_column_fixture.swift` renders the blank paper, the
 marking scheme and two students (handwriting is font-rendered on the answer
lines, so the ink is clean and high-contrast — easier than real cursive).

    swift tools/make_two_column_fixture.swift TestFixtures/TwoColumn

| File | Contents |
| --- | --- |
| `blank.pdf` | 12 questions, six per column, 19 marks |
| `marking-scheme.pdf` | scheme points per question |
| `students/Chan Tai Man.pdf` | every answer correct (18/18 by the scheme) |
| `students/Vicky Wong.pdf` | 1(d) blank, 2(b) wrong final, 2(e) answered "Lower" (wrong) |

## What it measured (2 Dec 2026, `deepseek-chat`, region + marking prompts)

- **Regions:** 12/12 refs returned, every answer box in the correct column, y
  ascending, multi-line answers 0.055 tall vs 0.032 for one line. 761 tokens.
- **Marking:** Chan 18/18 exact. Vicky 14 against a scheme total of 13 — the
  single disagreement was 2(e), where "Lower" is wrong on both marks but the
  model awarded one.
- **Budget:** marking one page cost ~750 output tokens. A reasoning model on the
  same prompt spent 7,200+ (see the provider fix in commit e5ca156).

The fixture exists because the teacher-reported papers are single-column, and
"the model mixes up two columns" was the leading hypothesis for misplaced marks.
On this layout it did not.

import Foundation

/// Marks a one-mark multiple-choice question by comparing two letters.
///
/// Section A on a paper like this one is a third of the total, and it is the
/// part a language model is least reliable at: the answer is a single
/// character read from a photograph of a tick, and the model has to weigh its
/// own reading of the image against a coordinate map that used to say `1. (`
/// and `8.0`. The scheme already holds the key as one letter, and the page
/// transcript now reads every answer, so the comparison can be exact: C
/// against B is a wrong answer, with no variance between runs and no tokens.
///
/// This replaces the model's mark for those questions rather than
/// second-guessing it. It only fires when both sides are unambiguous — a
/// single-letter key, a single-letter answer read from the page, and no
/// conflicting reading of the same question elsewhere on the paper. Every
/// other question, and every MCQ the transcript could not read, is left
/// exactly as the model marked it.
enum MultipleChoiceMarker {
    /// The scheme's key, for the questions that have one.
    ///
    /// A key is one letter and no more: "B" qualifies, "B — because the
    /// licence forbids redistribution" does not, because that is a written
    /// answer wearing a letter.
    static func key(from rubric: [ExtractedQuestion]) -> [String: Character] {
        var keys: [String: Character] = [:]
        for question in rubric {
            guard question.maxMark <= 1.001,
                  let letter = singleLetter(question.modelAnswer)
            else { continue }
            keys[QuestionRef.key(question.questionRef)] = letter
        }
        return keys
    }

    /// The answers a page transcript states, by question number.
    ///
    /// The transcripts put a grid in a Markdown table (`| 1. C | 2. D |`) and
    /// a single answer on its own line, so one pattern covers both. The
    /// guards matter: `1. CVS` is a written answer starting with a capital,
    /// not option C, and `115. B` is the recogniser duplicating a digit rather
    /// than question 15.
    static func answers(in transcript: String) -> [String: Character] {
        let pattern = "(?<![0-9])([0-9]{1,2})\\s*[.)]\\s*([A-E])(?![A-Za-z0-9])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let range = NSRange(transcript.startIndex..., in: transcript)
        var found: [String: Character] = [:]
        for match in regex.matches(in: transcript, range: range) {
            guard let numberRange = Range(match.range(at: 1), in: transcript),
                  let letterRange = Range(match.range(at: 2), in: transcript),
                  let letter = transcript[letterRange].first
            else { continue }
            let ref = String(transcript[numberRange])
            if found[ref] != nil { continue }
            found[ref] = letter
        }
        return found
    }

    /// Applies the key to a marking result.
    ///
    /// `transcripts` are in page order. A question whose answer appears twice
    /// with different letters is dropped from the comparison entirely: two
    /// readings that disagree are a reason to leave the model's judgement
    /// alone, not a reason to pick one.
    static func apply(
        to output: MarkingOutput,
        rubric: [ExtractedQuestion],
        transcripts: [String]
    ) -> MarkingOutput {
        let keys = key(from: rubric)
        guard !keys.isEmpty else { return output }

        var readings: [String: Character] = [:]
        var conflicts: Set<String> = []
        for transcript in transcripts {
            for (ref, letter) in answers(in: transcript) {
                if let existing = readings[ref], existing != letter {
                    conflicts.insert(ref)
                } else {
                    readings[ref] = letter
                }
            }
        }

        let questions = output.questions.map { marked -> MarkedQuestion in
            // The model echoes the ref in its own spelling — "1.", " 1 ",
            // "©1" after Smart Punctuation — so both sides are compared by
            // the same identity the rest of the app uses, not by string
            // equality on whatever arrived.
            let ref = QuestionRef.key(marked.questionRef)
            guard let keyLetter = keys[ref],
                  let chosen = readings[ref],
                  !conflicts.contains(ref)
            else { return marked }

            let correct = chosen == keyLetter
            return MarkedQuestion(
                questionRef: marked.questionRef,
                pageIndex: marked.pageIndex,
                anchorX: marked.anchorX,
                anchorY: marked.anchorY,
                awardedMark: correct ? marked.maxMark : 0,
                maxMark: marked.maxMark,
                feedback: correct
                    ? "Chose \(chosen) — the key answer, full mark."
                    : "Chose \(chosen); the key is \(keyLetter).",
                confidence: "high"
            )
        }
        return MarkingOutput(questions: questions, overallComment: output.overallComment)
    }

    // MARK: - Small pieces

    /// The letter a scheme's model answer commits to, if it commits to one.
    ///
    /// Schemes write the key two ways on the same paper: a bare `B`, and
    /// `B - Neutral wrists and breaks reduce strain…`. The explanation is
    /// useful, but it is not a written answer — the key is still one letter.
    /// What separates the two is punctuation right after the letter: `B —`,
    /// `B.`, `B)`, `B:` are keys, while `A computer needs a mouse` is a
    /// sentence that happens to start with an option letter.
    /// True when this question is multiple choice by the app's own rule: one
    /// mark, and the scheme's answer is a single letter. The margin groups a
    /// run only when every member answers this test — a column of one-mark
    /// written answers is left alone however cramped it looks.
    static func isMultipleChoice(modelAnswer: String, maxMark: Double) -> Bool {
        maxMark <= 1.001 && singleLetter(modelAnswer) != nil
    }

    /// The MCQ refs in a rubric, keyed the way results key them.
    static func multipleChoiceRefs(in specs: [QuestionSpec]) -> Set<String> {
        Set(specs.compactMap { spec in
            isMultipleChoice(modelAnswer: spec.modelAnswer, maxMark: spec.maxMark)
                ? QuestionRef.key(spec.questionRef)
                : nil
        })
    }

    private static func singleLetter(_ text: String) -> Character? {
        var stripped = trimmed(text).uppercased()
        while let first = stripped.first, !first.isLetter, !first.isNumber {
            stripped.removeFirst()
        }
        guard let letter = stripped.first, "ABCDE".contains(letter) else { return nil }
        // Spaces are not the signal: "B - reason" has one before the dash,
        // "A computer needs…" has one before a word. The punctuation after
        // the letter is.
        let rest = stripped.dropFirst().drop(while: { $0 == " " })
        guard let next = rest.first else { return letter }
        return "-–—:.,)".contains(next) ? letter : nil
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import Foundation

/// Question references are identifiers, not prose.
///
/// iOS Smart Punctuation turns a typed `(C)` into `©`, and a vision model
/// echoing a multiple-choice paper returns the same symbol. Once that happens
/// the ref stops matching the rubric, the crops and the marking output, so
/// every ref is reduced to plain characters at each boundary it crosses.
enum QuestionRef {
    /// The stored and displayed form.
    ///
    /// Plain ASCII letters, digits and the punctuation refs already use —
    /// `1(a)`, `2(b)(i)`, `3.1` — lowercased, with a bracket that wraps the
    /// whole ref removed: `(C)`, `©`, `©️` and `（Ｃ）` all become `c`.
    static func canonical(_ raw: String) -> String {
        var text = foldSymbols(raw)
        text = String(text.filter { character in
            character.isASCII
                && (character.isLetter || character.isNumber || "().-".contains(character))
        })
        var characters = Array(text.lowercased())
        while hasOuterParentheses(characters) {
            characters.removeFirst()
            characters.removeLast()
        }
        var result = String(characters)
        while let first = result.first, first == ")" { result.removeFirst() }
        while let last = result.last, last == "(" { result.removeLast() }
        var opens = result.filter { $0 == "(" }.count
        var closes = result.filter { $0 == ")" }.count
        while let last = result.last, last == ")", closes > opens {
            result.removeLast()
            closes -= 1
        }
        while let first = result.first, first == "(", opens > closes {
            result.removeFirst()
            opens -= 1
        }
        while let first = result.first, ".-".contains(first) { result.removeFirst() }
        while let last = result.last, ".-".contains(last) { result.removeLast() }
        return result
    }

    /// What the rubric editor holds while the teacher is still typing.
    ///
    /// A stock text field lets iOS replace a typed `(c)` with `©` before the
    /// binding is read, and the row then no longer reads like the paper it is
    /// marked against. Folding the symbol to `c` keeps the *match* right but
    /// still loses the brackets the teacher typed, so this restores the
    /// bracketed form instead. Brackets and dots are otherwise left alone
    /// until the ref is committed.
    static func typing(_ raw: String) -> String {
        var text = raw
        // Longest first: "©️" must not be caught by the plain form.
        for (symbol, typed) in [("©️", "(c)"), ("©", "(c)"),
                                ("®", "(r)"), ("™", "(tm)"),
                                ("℠", "(sm)"), ("℗", "(p)")] {
            text = text.replacingOccurrences(of: symbol, with: typed)
        }
        return foldSymbols(text)
    }

    /// Case- and space-insensitive text for comparing a ref with OCR output.
    /// Unlike `canonical`, it leaves other characters alone: OCR lines carry
    /// words the ref match deliberately ignores.
    static func foldForMatching(_ raw: String) -> String {
        foldSymbols(raw).lowercased().replacingOccurrences(of: " ", with: "")
    }

    /// Identity of a ref across spellings: `1(a)`, `1a` and `（１Ａ）` agree,
    /// as do `(C)` and `©`.
    static func key(_ raw: String) -> String {
        canonical(raw).filter { $0 != "(" && $0 != ")" }
    }

    /// The rubric's own spelling of a ref the model returned, so a result
    /// always points at the row it was marked against.
    static func resolve(_ raw: String, among refs: [String]) -> String {
        let wanted = key(raw)
        if let match = refs.first(where: { key($0) == wanted }) { return match }
        let canonical = canonical(raw)
        return canonical.isEmpty ? raw : canonical
    }

    /// Canonical refs with collisions made distinct. Two rows that reduce to
    /// the same characters — `(C)` and `c` — must not become one key, because
    /// results, crops and CSV columns are looked up by ref.
    static func uniqueRefs(for rawRefs: [String]) -> [String] {
        var taken = Set<String>()
        return rawRefs.enumerated().map { index, raw in
            var base = canonical(raw)
            if base.isEmpty { base = "q\(index + 1)" }
            var candidate = base
            var copy = 2
            while taken.contains(candidate) {
                candidate = "\(base)-\(copy)"
                copy += 1
            }
            taken.insert(candidate)
            return candidate
        }
    }

    /// Canonical refs with collisions made distinct, keeping the rubric's
    /// casing. Unlike `uniqueRefs`, a ref that only differs in case is left
    /// alone, so the UI identifier built from it does not change under the
    /// teacher.
    static func uniqueRefsCasePreserving(for rawRefs: [String]) -> [String] {
        var taken = Set<String>()
        return rawRefs.enumerated().map { index, raw in
            var base = canonicalCasePreserving(raw)
            if base.isEmpty { base = "q\(index + 1)" }
            var candidate = base
            var copy = 2
            while taken.contains(candidate) {
                candidate = "\(base)-\(copy)"
                copy += 1
            }
            taken.insert(candidate)
            return candidate
        }
    }

    /// The ref as the UI shows it: symbols folded, whitespace trimmed, case and
    /// brackets left alone.
    ///
    /// This is the display boundary. It must never lowercase: UI identifiers
    /// are built from the ref (`"scoreBox-" + display(ref)`), and the rubric
    /// decides the casing. `display("A1")` stays `"A1"`; only the characters
    /// iOS Smart Punctuation rewrites are folded.
    static func display(_ raw: String) -> String {
        foldSymbols(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `canonical` without the lowercasing when the ref already reads the way
    /// the rubric writes it. `A1` and `1(B)` survive; `(C)`, `©️` and
    /// `（Ｃ）` still fold to `c`.
    static func canonicalCasePreserving(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = canonical(trimmed)
        if canonical.lowercased() == trimmed.lowercased() { return trimmed }
        return canonical
    }

    // MARK: - Internals

    private static func foldSymbols(_ raw: String) -> String {
        // Compatibility mapping folds full-width forms and circled letters:
        // （Ｃ） → (C), ⓒ → c, ² → 2.
        // Scalars, not characters: "©️" is one grapheme cluster (U+00A9 +
        // U+FE0F), so a character-level replace of "©" would miss it.
        var text = ""
        for scalar in raw.precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar.value {
            case 0x00A9: text += "c"   // ©
            case 0x00AE: text += "r"   // ®
            case 0x2122: text += "tm"  // ™
            case 0x2120: text += "sm"  // ℠
            case 0x2117: text += "p"   // ℗
            case 0xFE0F, 0xFE0E: break // emoji presentation
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    /// True when the first and last characters are one matching pair, with no
    /// other top-level group between them — the wrapper in `(c)`, not the
    /// group in `1(a)`.
    private static func hasOuterParentheses(_ characters: [Character]) -> Bool {
        guard characters.count > 2, characters.first == "(", characters.last == ")" else {
            return false
        }
        var depth = 0
        for (index, character) in characters.enumerated() {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth < 0 { return false }
            if depth == 0 && index < characters.count - 1 { return false }
        }
        return depth == 0
    }
}

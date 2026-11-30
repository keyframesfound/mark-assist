import Foundation

/// Repairs the characters Vision substitutes for isolated letters.
///
/// Vision reads an MCQ grid against a dictionary of words, and a lone capital
/// has no context to lean on, so it reaches for the nearest glyph it knows:
/// on the pilot worksheet `1. C` came back as `1. (`, `8. D` as `8.0`, and
/// three answers came back as the Cyrillic А — identical in shape, a different
/// character, and not the answer the student ticked. The marking model is told
/// this text, so the substitutions have to go before the prompt is built.
///
/// Only short tokens are touched. A one- or two-character token made entirely
/// of lookalike Cyrillic or Greek letters has no other reading on a worksheet,
/// while a longer word keeps whatever script it was written in — this app also
/// recognises Traditional Chinese, where those characters are real.
enum OCRTextRepair {
    private static let homoglyphs: [Character: Character] = [
        "А": "A", "В": "B", "С": "C", "Е": "E", "Н": "H", "І": "I",
        "Ј": "J", "К": "K", "М": "M", "О": "O", "Р": "P", "Ѕ": "S",
        "Т": "T", "Х": "X", "У": "Y",
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "х": "x", "у": "y",
        "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Ι": "I",
        "Κ": "K", "Μ": "M", "Ν": "N", "Ο": "O", "Ρ": "P", "Τ": "T",
        "Υ": "Y", "Χ": "X",
    ]

    static func repair(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        return text
            .split(separator: " ", omittingEmptySubsequences: false)
            .map { repairToken(String($0)) }
            .joined(separator: " ")
    }

    /// Maps the lookalike letters in one whitespace-delimited token.
    ///
    /// The recogniser writes "6.А" as readily as "6. А", so the rule is a run
    /// of consecutive letters rather than the whole token: any run of one or
    /// two characters that is entirely lookalikes becomes Latin. Longer runs
    /// are left alone — a Greek word or a Chinese line is not a misread
    /// answer, and two characters is longer than any answer letter.
    private static func repairToken(_ token: String) -> String {
        var characters = Array(token)
        var index = 0
        while index < characters.count {
            guard characters[index].isLetter, homoglyphs[characters[index]] != nil else {
                index += 1
                continue
            }
            var end = index
            while end < characters.count,
                  characters[end].isLetter,
                  homoglyphs[characters[end]] != nil {
                end += 1
            }
            if end - index <= 2 {
                for position in index..<end {
                    characters[position] = homoglyphs[characters[position]]!
                }
            }
            index = end
        }
        return String(characters)
    }
}

extension OCRTextBlock {
    /// The same box with its text repaired. Geometry is untouched: the repair
    /// exists for what the prompt reads, not for where anything is drawn.
    var repaired: OCRTextBlock {
        let fixed = OCRTextRepair.repair(text)
        guard fixed != text else { return self }
        return OCRTextBlock(text: fixed, x: x, y: y, width: width, height: height)
    }
}

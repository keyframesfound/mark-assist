import Foundation

/// The paper's own order for question references.
///
/// A marking feed arrives in whatever order the model produced it, and a
/// page's answers are not always physically in question order either — a
/// student who ran out of room answers 3 above 2. Every surface that stacks
/// marks down the page needs one answer to "which question comes first", so
/// the comparison lives here once instead of in each caller.
///
/// The comparison splits a reference into runs of digits and runs of
/// everything between them, so numbers compare as numbers ("2" before "10")
/// and a plain part precedes its own sub-parts ("16", "16(a)", "16(b)", "17").
enum QuestionOrdering {
    /// One piece of a question reference: digits, or the punctuation and
    /// letters between them. Text is lowercased so ordering is
    /// case-insensitive.
    enum Token: Equatable, Sendable {
        case number(Int)
        case text(String)
    }

    /// A reference split into alternating digit and text runs. "16(a)(ii)"
    /// becomes [number(16), text("(a)(ii)")]: enough to put 16 first and then
    /// order its parts as printed.
    static func tokens(for reference: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentIsDigits = false

        func flush() {
            guard !current.isEmpty else { return }
            if currentIsDigits, let value = Int(current) {
                tokens.append(.number(value))
            } else {
                tokens.append(.text(current.lowercased()))
            }
            current = ""
        }

        for character in reference {
            let isDigit = character.isNumber
            if !current.isEmpty && isDigit != currentIsDigits { flush() }
            currentIsDigits = isDigit
            current.append(character)
        }
        flush()
        return tokens
    }

    /// -1 when lhs belongs above rhs, 1 below, 0 when they are the same
    /// reference once case is folded.
    static func compare(_ lhs: String, _ rhs: String) -> Int {
        let left = tokens(for: lhs)
        let right = tokens(for: rhs)
        for (a, b) in zip(left, right) where a != b {
            switch (a, b) {
            case let (.number(x), .number(y)):
                return x < y ? -1 : 1
            case let (.text(x), .text(y)):
                return x < y ? -1 : 1
            case (.number, .text):
                return -1
            case (.text, .number):
                return 1
            }
        }
        if left.count == right.count { return 0 }
        return left.count < right.count ? -1 : 1
    }

    static func isOrderedBefore(_ lhs: String, _ rhs: String) -> Bool {
        compare(lhs, rhs) < 0
    }

    /// A stable sort: items with equal keys keep the order they arrived in, so
    /// two questions the paper reads as equal never swap places between runs.
    static func sorted<T>(_ items: [T], by reference: (T) -> String) -> [T] {
        items.enumerated()
            .sorted { lhs, rhs in
                let order = compare(reference(lhs.element), reference(rhs.element))
                if order != 0 { return order < 0 }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func sortedReferences(_ references: [String]) -> [String] {
        sorted(references, by: { $0 })
    }
}

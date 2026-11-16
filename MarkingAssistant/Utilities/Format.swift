import Foundation

enum Format {
    /// "28" or "28.5" — never "28.0".
    static func mark(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    /// "24 / 35" with clean halves.
    static func score(_ value: Double, max maxMark: Double) -> String {
        "\(mark(value)) / \(mark(maxMark))"
    }

    /// "14 Nov 2026" for card subtitles.
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

import Foundation
import UIKit
import Vision

/// Reads a hand-written mark — "2" or "2/3" — from the teacher's fresh ink
/// and hands back the number. Only the recent strokes are rendered (never
/// the printed worksheet beneath them), so recognition sees one clean
/// gesture on a blank card; anything it cannot read confidently stays ink.
///
/// Sister to `MarkGestureClassifier`: that one settles questions with ticks
/// and crosses, this one with the number itself. `CanvasPageView` hands it the
/// teacher's fresh ink; where it was written decides whose mark it is, so a
/// score under the answer reads exactly like one in the red box.
enum WrittenMarkRecognizer {
    /// A recognized mark. `outOf` is set when the teacher wrote the fraction
    /// form ("2/3"); a bare digit carries just the value.
    struct Candidate: Equatable {
        var mark: Double
        var outOf: Double?
    }

    /// Reads the group of strokes as a whole — "2/3" is three strokes — and
    /// falls back to the newest stroke alone when the group is too sprawling
    /// to be one number. Without that fallback, a tick the classifier missed
    /// earlier in the row sat in the group and made the digit beside it
    /// unreadable.
    static func recognize(_ strokes: [[CGPoint]]) async -> Candidate? {
        var groups: [[[CGPoint]]] = []
        if isCompactCluster(strokes) { groups.append(strokes) }
        if let newest = strokes.last { groups.append([newest]) }

        for group in groups where isCompactCluster(group) {
            guard let cgImage = render(group)?.cgImage else { continue }
            if let candidate = await read(cgImage) { return candidate }
        }
        return nil
    }

    private static func read(_ cgImage: CGImage) async -> Candidate? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // Both engines, then pick: fractions ("2/3") are the most
                // specific form, and .fast reads lone digits more willingly
                // than .accurate (which dismisses single glyphs entirely).
                var readings: [String] = []
                for level in [VNRequestTextRecognitionLevel.fast, .accurate] {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = level
                    // Raw characters, not words — a lone "2" must never be
                    // "corrected" into prose.
                    request.usesLanguageCorrection = false
                    request.recognitionLanguages = ["en-US"]
                    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    do {
                        try handler.perform([request])
                        readings.append((request.results ?? [])
                            .compactMap { $0.topCandidates(1).first?.string }
                            .joined(separator: " "))
                    } catch {
                        // One engine failing is fine; the other may read it.
                    }
                }
                continuation.resume(returning: pick(from: readings))
            }
        }
    }

    // MARK: Parsing

    /// Classic single-glyph confusions Vision makes on isolated digits —
    /// mapped back so a bare "1" read as "I" still counts. A score box holds
    /// exactly one number, so mapping generously here is safe: the worst case
    /// is a digit that reads like a different digit and is still in range.
    private static let ocrConfusions: [Character: Character] = [
        "O": "0", "o": "0", "D": "0", "I": "1", "l": "1", "L": "1", "|": "1",
        "S": "5", "s": "5", "B": "8", "b": "6", "Z": "2", "z": "2",
        "G": "6", "g": "9", "q": "9", "A": "4", "T": "7",
    ]

    /// Chooses the mark from the engine readings: a fraction form ("2/3")
    /// wins over a bare digit — it carries its own evidence — and the first
    /// engine to produce any valid form is trusted.
    private static func pick(from readings: [String]) -> Candidate? {
        var bare: Candidate?
        for reading in readings {
            guard let candidate = parse(reading) else { continue }
            if candidate.outOf != nil { return candidate }
            if bare == nil { bare = candidate }
        }
        return bare
    }

    /// Accepts exactly the forms a teacher writes beside an answer: "2",
    /// "2/3", "0.5", "2 / 3". Anything else — prose, letters, stray
    /// punctuation — is not a mark and returns nil.
    static func parse(_ text: String) -> Candidate? {
        let cleaned = String(
            text.replacingOccurrences(of: " ", with: "").map { ocrConfusions[$0] ?? $0 }
        )
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".\"'`"))
        guard (1...7).contains(cleaned.count) else { return nil }

        if cleaned.contains("/") {
            let parts = cleaned.split(separator: "/")
            guard parts.count == 2,
                  let mark = Double(parts[0]),
                  let outOf = Double(parts[1]),
                  mark >= 0, outOf > 0 else { return nil }
            return Candidate(mark: mark, outOf: outOf)
        }

        // Digits with at most one decimal point: half marks are ordinary in
        // this class, so "2.5" must survive recognition just like "2".
        let allowed = CharacterSet(charactersIn: "0123456789.")
        guard cleaned.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              cleaned.filter({ $0 == "." }).count <= 1,
              let mark = Double(cleaned), mark >= 0 else { return nil }
        return Candidate(mark: mark, outOf: nil)
    }

    // MARK: Gating

    /// A written mark is a small cluster of a few strokes. The gates are
    /// deliberately wide: a score written quickly and large beside an answer
    /// is still a score, and rejecting it because it is 300 points tall was
    /// the main reason handwriting appeared to be ignored. The box it was
    /// written in already supplies the context, so size is a sanity check,
    /// not a filter.
    static func isCompactCluster(_ strokes: [[CGPoint]]) -> Bool {
        guard (1...6).contains(strokes.count) else { return false }
        let all = strokes.flatMap { $0 }
        guard all.count > 3,
              let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
              let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return false }
        let width = maxX - minX
        let height = maxY - minY
        guard width >= 6, height >= 8, width <= 700, height <= 700 else { return false }
        let ratio = width / max(height, 1)
        return ratio > 0.15 && ratio < 6
    }

    // MARK: Rendering

    /// The strokes alone on a white card, scaled up so single digits are
    /// thick and legible for Vision.
    private static func render(_ strokes: [[CGPoint]]) -> UIImage? {
        let all = strokes.flatMap { $0 }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
              let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return nil }

        let pad: CGFloat = 14
        let rawWidth = max(maxX - minX, 1) + pad * 2
        let rawHeight = max(maxY - minY, 1) + pad * 2
        let scale = min(5, max(1.5, 140 / rawHeight))

        let size = CGSize(width: rawWidth * scale, height: rawHeight * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let path = UIBezierPath()
            for stroke in strokes {
                guard let first = stroke.first else { continue }
                path.move(to: CGPoint(
                    x: (first.x - minX + pad) * scale,
                    y: (first.y - minY + pad) * scale
                ))
                for point in stroke.dropFirst() {
                    path.addLine(to: CGPoint(
                        x: (point.x - minX + pad) * scale,
                        y: (point.y - minY + pad) * scale
                    ))
                }
            }
            path.lineWidth = 4.5 * scale
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            UIColor.black.setStroke()
            path.stroke()
        }
    }
}

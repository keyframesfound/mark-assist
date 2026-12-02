import AppKit
import CoreGraphics
import Foundation

// Builds a dense two-column quiz: blank paper, marking scheme, and a student
// copy with handwriting-like ink on the answer lines. Deterministic.

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                 ? CommandLine.arguments[1]
                 : "/tmp/two-column")
for d in ["", "/students"] {
    try? FileManager.default.createDirectory(
        at: outDir.appendingPathComponent(d), withIntermediateDirectories: true)
}

let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
let margin: CGFloat = 34
let gutter: CGFloat = 22
let columnWidth = (pageRect.width - margin * 2 - gutter) / 2
let leftX = margin
let rightX = margin + columnWidth + gutter

struct Q {
    let ref: String
    let text: [String]         // printed question lines
    let marks: Int
    let answerLines: Int
    let studentAnswer: [String] // handwritten lines (student copy only)
    let schemeAnswer: [String]
}

let leftQuestions: [Q] = [
    Q(ref: "1(a)", text: ["Name the gas released when", "hydrogen peroxide is added", "to manganese dioxide. (1)"],
      marks: 1, answerLines: 1, studentAnswer: ["Oxygen"], schemeAnswer: ["oxygen / O2"]),
    Q(ref: "1(b)", text: ["State the test you would use to", "identify this gas. (1)"],
      marks: 1, answerLines: 1, studentAnswer: ["It relights a glowing splint"], schemeAnswer: ["glowing splint relights"]),
    Q(ref: "1(c)", text: ["Explain why the mass of the", "flask decreases during the", "reaction. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["Because the oxygen gas escapes", "from the flask into the room"],
      schemeAnswer: ["a gas is produced (1)", "which escapes to the surroundings (1)"]),
    Q(ref: "1(d)", text: ["Write the word equation for", "the reaction. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["hydrogen peroxide → water + oxygen"],
      schemeAnswer: ["hydrogen peroxide (1)", "→ water + oxygen (1)"]),
    Q(ref: "1(e)", text: ["Manganese dioxide is not used", "up. What is its role called? (1)"],
      marks: 1, answerLines: 1, studentAnswer: ["It is a catalyst"], schemeAnswer: ["catalyst"]),
    Q(ref: "1(f)", text: ["Give one reason the flask is", "warmed before the reaction. (1)"],
      marks: 1, answerLines: 1, studentAnswer: ["To speed up the reaction"], schemeAnswer: ["increases rate of reaction"]),
]

let rightQuestions: [Q] = [
    Q(ref: "2(a)", text: ["A car travels 120 m in 8 s.", "Calculate its average speed. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["v = s / t = 120 / 8", "= 15 m/s"],
      schemeAnswer: ["v = s/t (1)", "15 m/s (1)"]),
    Q(ref: "2(b)", text: ["The car then accelerates at", "2.5 m/s2 for 4 s. Calculate the", "final speed. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["v = u + at = 15 + 2.5 x 4", "= 25 m/s"],
      schemeAnswer: ["v = u + at (1)", "25 m/s (1)"]),
    Q(ref: "2(c)", text: ["Sketch what a distance-time", "graph for part (b) looks like. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["Straight line going up,", "steeper than before"],
      schemeAnswer: ["straight line with positive gradient (1)", "gradient steeper after 8 s (1)"]),
    Q(ref: "2(d)", text: ["State the unit of acceleration. (1)"],
      marks: 1, answerLines: 1, studentAnswer: ["m/s2"], schemeAnswer: ["m/s2 (accept m s-2)"]),
    Q(ref: "2(e)", text: ["A second car covers the same", "120 m in 6 s. Is its average", "speed higher or lower? (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["Higher, because it takes", "less time for the same distance"],
      schemeAnswer: ["higher (1)", "less time for same distance (1)"]),
    Q(ref: "2(f)", text: ["Explain why the average speed", "of a car is not usually equal to", "its final speed. (2)"],
      marks: 2, answerLines: 2, studentAnswer: ["Because it changes speed", "during the journey"],
      schemeAnswer: ["speed changes during the journey (1)", "average is over whole time (1)"]),
]

func handwritingFont(_ size: CGFloat) -> NSFont {
    for name in ["Bradley Hand", "BradleyHandITCTT-Bold", "Noteworthy-Bold", "ChalkboardSE-Regular"] {
        if let f = NSFont(name: name, size: size) { return f }
    }
    return NSFont(name: "Helvetica-Oblique", size: size) ?? .systemFont(ofSize: size)
}

enum Variant { case blank, scheme, student }

/// Per-student answers, so two students are not the same file.
var answerOverrides: [String: [String]] = [:]

func draw(in url: URL, variant: Variant) {
    var mediaBox = pageRect
    guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else { return }
    ctx.beginPDFPage(nil)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns

    let printed: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "Helvetica", size: 9) ?? .systemFont(ofSize: 9),
        .foregroundColor: NSColor.black,
    ]
    let heading: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "Helvetica-Bold", size: 11) ?? .boldSystemFont(ofSize: 11),
        .foregroundColor: NSColor.black,
    ]
    let hand: [NSAttributedString.Key: Any] = [
        .font: handwritingFont(12),
        .foregroundColor: NSColor(calibratedRed: 0.09, green: 0.20, blue: 0.62, alpha: 1),
    ]
    let small: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "Helvetica", size: 7) ?? .systemFont(ofSize: 7),
        .foregroundColor: NSColor.darkGray,
    ]

    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ attrs: [NSAttributedString.Key: Any]) {
        (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
    }

    // Header
    text("F.2 Science — Quiz 3 (two-column layout)", leftX, pageRect.height - margin - 10, heading)
    text("Answer all questions in the spaces provided.", leftX, pageRect.height - margin - 24, small)
    text("Marks: ______ / 19", pageRect.width - margin - 90, pageRect.height - margin - 24, small)
    let rule = NSBezierPath()
    rule.move(to: NSPoint(x: leftX, y: pageRect.height - margin - 32))
    rule.line(to: NSPoint(x: pageRect.width - margin, y: pageRect.height - margin - 32))
    rule.lineWidth = 0.6
    NSColor.black.setStroke(); rule.stroke()

    // Column separator
    let sep = NSBezierPath()
    sep.move(to: NSPoint(x: leftX + columnWidth + gutter / 2, y: margin))
    sep.line(to: NSPoint(x: leftX + columnWidth + gutter / 2, y: pageRect.height - margin - 44))
    sep.lineWidth = 0.4
    NSColor(white: 0.75, alpha: 1).setStroke(); sep.stroke()

    var cursorY = pageRect.height - margin - 58

    func drawColumn(_ questions: [Q], x: CGFloat) -> CGFloat {
        var y = cursorY
        for q in questions {
            text(q.ref, x, y, heading)
            y -= 13
            for line in q.text {
                text(line, x, y, printed)
                y -= 11
            }
            y -= 2
            for i in 0..<q.answerLines {
                let lineY = y - 2
                let p = NSBezierPath()
                p.move(to: NSPoint(x: x, y: lineY))
                p.line(to: NSPoint(x: x + columnWidth, y: lineY))
                p.lineWidth = 0.35
                NSColor(white: 0.35, alpha: 1).setStroke(); p.stroke()

                let answers = answerOverrides[q.ref] ?? q.studentAnswer
                if variant == .student, i < answers.count {
                    // Slight, deterministic wobble so the ink is not a font demo.
                    let jitter = CGFloat((q.ref.count * 7 + i * 13) % 5) / 10
                    text(answers[i], x + 4 + jitter, lineY + 2, hand)
                }
                if variant == .scheme, i < q.schemeAnswer.count {
                    text(q.schemeAnswer[i], x + 4, lineY + 2, hand)
                }
                y -= 26
            }
            y -= 10
        }
        return y
    }

    cursorY = pageRect.height - margin - 58
    let leftEnd = drawColumn(leftQuestions, x: leftX)
    let rightEnd = drawColumn(rightQuestions, x: rightX)
    _ = (leftEnd, rightEnd)

    if variant == .scheme {
        text("Marking scheme — one mark per point, accept equivalent wording.",
             leftX, margin + 8, small)
    }

    NSGraphicsContext.restoreGraphicsState()
    ctx.endPDFPage()
    ctx.closePDF()
}

draw(in: outDir.appendingPathComponent("blank.pdf"), variant: .blank)
draw(in: outDir.appendingPathComponent("marking-scheme.pdf"), variant: .scheme)
draw(in: outDir.appendingPathComponent("students/Chan Tai Man.pdf"), variant: .student)
// A weaker paper: one blank answer, one wrong, one short.
answerOverrides = [
    "1(d)": [],
    "2(b)": ["v = u + at = 15 + 2.5 x 4", "= 35 m/s"],
    "2(e)": ["Lower"],
]
draw(in: outDir.appendingPathComponent("students/Vicky Wong.pdf"), variant: .student)

print("wrote", outDir.path)
for f in ["blank.pdf", "marking-scheme.pdf", "students/Chan Tai Man.pdf", "students/Vicky Wong.pdf"] {
    let url = outDir.appendingPathComponent(f)
    let size = (try? Data(contentsOf: url))?.count ?? 0
    print(" ", f, size, "bytes")
}

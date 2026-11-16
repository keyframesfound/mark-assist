// Run with: swift tools/make_class_set.swift <output-dir>
// Generates a realistic class set for Drive testing: one marking scheme plus
// eight student submissions with varied answer quality, handwriting fonts,
// and ink colours. Same question paper layout as tools/make_samples.swift so
// rubric anchors stay compatible.
import AppKit
import Foundation

let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "build/test-drive/HW3"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)

func pdfContext(_ path: String) -> CGContext {
    var mediaBox = pageRect
    return CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &mediaBox, nil)!
}

func drawText(_ ctx: CGContext, _ text: String, at point: CGPoint, size: CGFloat = 11, bold: Bool = false, color: NSColor = .black) {
    let font: NSFont = bold
        ? NSFont.boldSystemFont(ofSize: size)
        : NSFont.systemFont(ofSize: size)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
    ]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    (text as NSString).draw(at: point, withAttributes: attributes)
    NSGraphicsContext.restoreGraphicsState()
}

let blankQuestions: [(String, String)] = [
    ("1(a)", "A 4.0 kg block rests on a frictionless table. A horizontal force of 10 N is applied to it. State the equation linking force, mass and acceleration. (2 marks)"),
    ("1(b)", "Calculate the acceleration of the block. (2 marks)"),
    ("1(c)", "The force is increased to 18 N. Calculate the new acceleration. (1 mark)"),
    ("2(a)", "A ball is thrown vertically upwards at 12 m/s. Calculate the maximum height reached. (3 marks)"),
    ("2(b)", "State the assumption you made in your calculation. (1 mark)"),
    ("3(a)", "Define momentum and state its unit. (2 marks)"),
    ("3(b)", "A 0.5 kg trolley moving at 4 m/s collides with a stationary 1.5 kg trolley. They move off together. Calculate their common speed. (3 marks)"),
    ("4",   "Explain, in terms of forces, why a passenger continues moving forwards when a bus stops suddenly. (3 marks)"),
]

// Per-student answer profile. Empty string = question left blank.
struct Student {
    let name: String
    let font: String      // handwriting-style font
    let ink: (CGFloat, CGFloat, CGFloat)
    let answers: [String: String]
}

let students: [Student] = [
    Student(name: "Chan Tai Man", font: "Marker Felt", ink: (0.1, 0.2, 0.6), answers: [
        "1(a)": "F = ma",
        "1(b)": "a = F/m = 10 / 4 = 2.5 m/s²",
        "1(c)": "a = 18/4 = 4.5 m/s²",
        "2(a)": "v² = u² - 2gh → h = 144/19.6 = 7.35 m",
        "2(b)": "g = 9.8 m/s², no air resistance",
        "3(a)": "p = mv, unit kg m/s",
        "3(b)": "momentum before = 0.5 × 4 = 2 kg m/s, v = 2/2 = 1 m/s",
        "4": "no resultant force acts on the passenger so they keep moving (inertia)",
    ]),
    Student(name: "Wong Siu Ling", font: "Snell Roundhand", ink: (0.05, 0.35, 0.15), answers: [
        "1(a)": "F = ma  (Newton's 2nd law)",
        "1(b)": "a = F ÷ m = 10 N ÷ 4.0 kg = 2.5 m/s²",
        "1(c)": "a = 18 N ÷ 4.0 kg = 4.5 m/s²",
        "2(a)": "u = 12 m/s, at max height v = 0\nv² = u² − 2gh → 0 = 144 − 19.6h → h = 7.35 m",
        "2(b)": "Air resistance is neglected and g = 9.8 m/s² is constant.",
        "3(a)": "Momentum p = mv; unit: kg·m/s (N·s also accepted)",
        "3(b)": "Total momentum conserved: 0.5(4) + 1.5(0) = (2.0)v → v = 1.0 m/s",
        "4": "The bus decelerates but the passenger has no horizontal resultant force on them, so by inertia they continue at the original velocity relative to the ground until something (seat belt) applies a force.",
    ]),
    Student(name: "Lee Ka Yan", font: "Chalkboard SE", ink: (0.45, 0.1, 0.5), answers: [
        "1(a)": "F = ma",
        "1(b)": "a = F/m = 10/4 = 25 m/s²",   // arithmetic slip
        "1(c)": "a = 18/4 = 4.5 m/s²",
        "2(a)": "h = u²/2g = 144/19.6 = 7.3 m",
        "2(b)": "ignore air resistance",
        "3(a)": "p = mv",                      // unit missing
        "3(b)": "0.5 × 4 = 1.5 × v → v = 2/1.5 = 1.33 m/s",  // forgot combined mass
        "4": "because of inertia the person keeps moving forward",
    ]),
    Student(name: "Cheung Ho Yin", font: "Bradley Hand", ink: (0.55, 0.15, 0.15), answers: [
        "1(a)": "F = m + a",                   // wrong equation
        "1(b)": "a = 10 + 4 = 14 m/s²",
        "1(c)": "4.5 m/s²",
        "2(a)": "h = 12 × 2 = 24 m",           // wrong kinematics
        "2(b)": "",
        "3(a)": "momentum is how fast something moves, unit km/h",
        "3(b)": "v = 4 m/s",
        "4": "the bus stops so the person falls forward",
    ]),
    Student(name: "Lam Wai Kwan", font: "Noteworthy", ink: (0.2, 0.2, 0.7), answers: [
        "1(a)": "F = ma",
        "1(b)": "2.5 m/s²",
        "1(c)": "4.5 m/s²",
        "2(a)": "7.35 m",
        "2(b)": "",
        "3(a)": "",
        "3(b)": "1 m/s",
        "4": "",
    ]),
    Student(name: "Ho Chun Kit", font: "Comic Sans MS", ink: (0.0, 0.3, 0.4), answers: [
        "1(a)": "F = ma",
        "1(b)": "a = F/m = 18/4",              // wrong substitution, method right
        "1(c)": "4.5 m/s²",
        "2(a)": "v² = u² − 2gh = 144 − 19.6h", // no final answer
        "2(b)": "g constant",
        "3(a)": "p = mv, kg m/s",
        "3(b)": "momentum conserved, total mass = 0.5 + 1.5 = 2 kg, v = 2/2 = 1 m/s",
        "4": "no resultant force on passenger → keeps moving (Newton's first law)",
    ]),
    Student(name: "Ng Ka Ho", font: "Marker Felt", ink: (0.5, 0.35, 0.05), answers: [
        "1(a)": "F = ma",
        "1(b)": "a = 10/4 = 2.5 m/s",          // unit errors throughout
        "1(c)": "4.5 m/s",
        "2(a)": "7.35 m/s",
        "2(b)": "g = 9.8 m/s",
        "3(a)": "p = mv, unit m/s",
        "3(b)": "1 m/s²",
        "4": "inertia keeps the passenger moving forward when bus brakes",
    ]),
    Student(name: "Tam Hoi Ching", font: "Snell Roundhand", ink: (0.1, 0.25, 0.55), answers: [
        "1(a)": "F = ma (resultant force = mass × acceleration)",
        "1(b)": "a = F/m = 10 N / 4.0 kg = 2.5 m/s²",
        "1(c)": "a = 18 N / 4.0 kg = 4.5 m/s²",
        "2(a)": "Take downward as positive, v = 0 at top:\n0 = (12)² − 2(9.8)h → h = 144/19.6 = 7.35 m",
        "2(b)": "g = 9.8 m/s² constant; air resistance neglected.",
        "3(a)": "Momentum p = mv, unit kg·m/s",
        "3(b)": "p_before = 0.5 × 4 + 1.5 × 0 = 2.0 kg·m/s; p_after = (0.5+1.5)v → v = 1.0 m/s",
        "4": "By Newton's first law, with no resultant horizontal force the passenger stays at constant velocity while the bus decelerates, so they lurch forwards.",
    ]),
]

// A blank paper is rendered as a submission whose answer space is reserved but
// never inked, so its question positions and page breaks match the students'.
let blankPaper = Student(name: "Blank Version", font: "Helvetica", ink: (0, 0, 0), answers: [:])

func drawSubmission(_ ctx: CGContext, student: Student, isBlank: Bool = false) {
    let ink = NSColor(calibratedRed: student.ink.0, green: student.ink.1, blue: student.ink.2, alpha: 1)
    let handFont = NSFont(name: student.font, size: 12) ?? NSFont.systemFont(ofSize: 12)

    func drawAnswer(_ text: String, x: CGFloat, y: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        // naive wrap at ~60 chars so long explanations stay inside the page
        var allLines: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            var line = ""
            for word in rawLine.components(separatedBy: " ") {
                if line.count + word.count > 60 {
                    allLines.append(line)
                    line = word
                } else {
                    line = line.isEmpty ? word : line + " " + word
                }
            }
            allLines.append(line)
        }
        for (i, line) in allLines.enumerated() {
            (line as NSString).draw(
                at: CGPoint(x: x, y: y - CGFloat(i) * 15),
                withAttributes: [.font: handFont, .foregroundColor: ink, .paragraphStyle: paragraph]
            )
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(pageRect)

    drawText(ctx, "S.4 PHYSICS — HOMEWORK 3", at: CGPoint(x: 48, y: 790), size: 16, bold: true)
    drawText(ctx, "Newton's Laws  ·  Total 35 marks  ·  Answer ALL questions", at: CGPoint(x: 48, y: 768), size: 10, color: .darkGray)
    drawText(ctx, "Name: ", at: CGPoint(x: 430, y: 790), size: 11)
    if isBlank {
        ctx.setStrokeColor(CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
        ctx.setLineWidth(0.8)
        ctx.move(to: CGPoint(x: 468, y: 786))
        ctx.addLine(to: CGPoint(x: 552, y: 786))
        ctx.strokePath()
    } else {
        drawAnswer(student.name, x: 480, y: 788)
    }

    ctx.setStrokeColor(CGColor(red: 0.78, green: 0.16, blue: 0.16, alpha: 1))
    ctx.setLineWidth(2)
    ctx.move(to: CGPoint(x: 70, y: 40))
    ctx.addLine(to: CGPoint(x: 70, y: 745))
    ctx.strokePath()

    var y: CGFloat = 730
    for (index, question) in blankQuestions.enumerated() {
        let (ref, body) = question
        drawText(ctx, ref, at: CGPoint(x: 84, y: y), size: 11, bold: true)
        let lines = body.components(separatedBy: " ")
        var line = ""
        var lineY = y
        for word in lines {
            if line.count + word.count > 72 {
                drawText(ctx, line, at: CGPoint(x: 120, y: lineY))
                lineY -= 16
                line = word
            } else {
                line = line.isEmpty ? word : line + " " + word
            }
        }
        drawText(ctx, line, at: CGPoint(x: 120, y: lineY))
        y = lineY - 16

        let answer = isBlank ? "" : (student.answers[ref] ?? "")
        if isBlank || !answer.isEmpty {
            // Blank paper keeps an empty ruled answer space; submissions ink over it.
            ctx.setStrokeColor(CGColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1))
            ctx.setLineWidth(0.8)
            ctx.move(to: CGPoint(x: 120, y: y - 26))
            ctx.addLine(to: CGPoint(x: 550, y: y - 26))
            ctx.strokePath()
            if !answer.isEmpty {
                drawAnswer(answer, x: 124, y: y - 22)
            }
            y -= 44
        }
        y -= 8
        if index == 3 {
            ctx.endPDFPage()
            ctx.beginPDFPage(nil)
            drawText(ctx, "S.4 PHYSICS — HOMEWORK 3 (continued)", at: CGPoint(x: 48, y: 790), size: 13, bold: true)
            y = 750
        } else if y < 90 && index < blankQuestions.count - 1 {
            ctx.endPDFPage()
            ctx.beginPDFPage(nil)
            y = 780
        }
    }
    ctx.endPDFPage()
}

// Marking scheme (same content as the bundled sample).
do {
    let ctx = pdfContext("\(outDir)/HW3 Marking Scheme.pdf")
    ctx.beginPDFPage(nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(pageRect)
    drawText(ctx, "MARKING SCHEME — HW 3 (Total 35)", at: CGPoint(x: 48, y: 790), size: 15, bold: true)
    let scheme: [String] = [
        "1(a) 1M for F = ma stated. 1A for correct symbols.  (2)",
        "1(b) 1M for a = F/m with substitution 10/4. 1A for 2.5 m/s².  (2)",
        "1(c) 1A for 4.5 m/s².  (1)",
        "2(a) 1M for v² = u² − 2gh. 1M for substitution. 1A for 7.35 m.  (3)",
        "2(b) 1A for assuming g = 9.8 m/s² and no air resistance.  (1)",
        "3(a) 1A for p = mv. 1A for unit kg·m/s.  (2)",
        "3(b) 1M for momentum conservation. 1M for total mass 2.0 kg. 1A for 1 m/s.  (3)",
        "4   1A for no resultant force. 1A for inertia / continues at constant velocity. 1A for clear explanation.  (3)",
        "",
        "Sub-total Part A: 17 marks",
        "",
        "5(a)–5(d): Extended response questions on F = ma applications, free-body diagrams (6 marks each of 4 parts in Part B = 18 marks).",
        "5(a) 1M correct diagram, 1A labels. (2 each × 4 parts)",
        "",
        "Notes: award method marks (M) for correct approach even with arithmetic slips; award answer marks (A) only for correct value with unit.",
    ]
    var y: CGFloat = 760
    for line in scheme {
        drawText(ctx, line, at: CGPoint(x: 48, y: y), size: 10.5)
        y -= 17
    }
    ctx.endPDFPage()
    ctx.closePDF()
    print("HW3 Marking Scheme.pdf")
}

// One PDF per student, named by student (how the import pipeline maps files).
for student in students {
    let path = "\(outDir)/\(student.name).pdf"
    let ctx = pdfContext(path)
    ctx.beginPDFPage(nil)
    drawSubmission(ctx, student: student)
    ctx.closePDF()
    print("\(student.name).pdf")
}

// The blank paper the students answered on — the wizard's "Blank Version" pick.
do {
    let ctx = pdfContext("\(outDir)/HW3 Blank Version.pdf")
    ctx.beginPDFPage(nil)
    drawSubmission(ctx, student: blankPaper, isBlank: true)
    ctx.closePDF()
    print("HW3 Blank Version.pdf")
}
print("→ \(students.count + 2) PDFs in \(outDir)")

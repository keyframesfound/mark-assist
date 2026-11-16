// Run with: swift tools/make_samples.swift <output-dir>
// Generates sample PDFs used for simulator testing: a blank question paper,
// a typed marking scheme, and one filled-in student submission.
import AppKit
import Foundation

let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "MarkingAssistant/Resources/SampleDocs"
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

func drawQuestionPaper(_ ctx: CGContext, filled: Bool) {
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(pageRect)

    drawText(ctx, "S.4 PHYSICS — HOMEWORK 3", at: CGPoint(x: 48, y: 790), size: 16, bold: true)
    drawText(ctx, "Newton's Laws  ·  Total 35 marks  ·  Answer ALL questions", at: CGPoint(x: 48, y: 768), size: 10, color: .darkGray)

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
        // naive wrap at ~72 chars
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

        if filled {
            let answers = [
                "1(a)": "F = ma",
                "1(b)": "a = F/m = 10 / 4 = 2.5 m/s²",
                "1(c)": "a = 18/4 = 4.5 m/s²",
                "2(a)": "v² = u² - 2gh → h = 144/19.6 = 7.35 m",
                "2(b)": "g = 9.8 m/s², no air resistance",
                "3(a)": "p = mv, unit kg m/s",
                "3(b)": "momentum before = 0.5 × 4 = 2 kg m/s, v = 2/2 = 1 m/s",
                "4": "no resultant force acts on the passenger so they keep moving (inertia)",
            ]
            let answer = answers[ref] ?? ""
            if !answer.isEmpty {
                // handwriting-ish answer on a ruled line
                ctx.setStrokeColor(CGColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1))
                ctx.setLineWidth(0.8)
                ctx.move(to: CGPoint(x: 120, y: y - 26))
                ctx.addLine(to: CGPoint(x: 550, y: y - 26))
                ctx.strokePath()
                if let markerFont = NSFont(name: "Marker Felt", size: 12) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                    (answer as NSString).draw(
                        at: CGPoint(x: 124, y: y - 22),
                        withAttributes: [.font: markerFont, .foregroundColor: NSColor(calibratedRed: 0.1, green: 0.2, blue: 0.6, alpha: 1)]
                    )
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    drawText(ctx, answer, at: CGPoint(x: 124, y: y - 22), color: NSColor(calibratedRed: 0.1, green: 0.2, blue: 0.6, alpha: 1))
                }
                y -= 44
            }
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

// Blank question paper (2 pages).
do {
    let ctx = pdfContext("\(outDir)/SampleBlankPaper.pdf")
    ctx.beginPDFPage(nil)
    drawQuestionPaper(ctx, filled: false)
    ctx.closePDF()
    print("SampleBlankPaper.pdf")
}

// Typed marking scheme (1 page).
do {
    let ctx = pdfContext("\(outDir)/SampleMarkingScheme.pdf")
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
    print("SampleMarkingScheme.pdf")
}

// Filled student submission "Chan Tai Man.pdf" (blank paper + answers).
do {
    let ctx = pdfContext("\(outDir)/Chan Tai Man.pdf")
    ctx.beginPDFPage(nil)
    drawQuestionPaper(ctx, filled: true)
    ctx.closePDF()
    print("Chan Tai Man.pdf")
}

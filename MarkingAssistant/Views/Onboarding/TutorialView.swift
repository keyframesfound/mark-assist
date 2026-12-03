import SwiftUI
import UIKit

// MARK: - Tutorial
//
// Three pages, each one a thing the teacher has to do rather than read about:
// turn on Scribble and prove it by writing a mark beside a real question,
// crop a question on a real paper and pick the rubric rows it answers, and tap
// a mark to see the reasoning behind it.
//
// The paper is the bundled sample, built into a throwaway class when the
// tutorial opens and deleted the moment it closes — the walkthrough is a
// rehearsal, not a document they inherit.

/// The tutorial is read at arm's length on an iPad, not glanced at while
/// marking. Its type scale is deliberately a step or two above the app's.
private enum TFont {
    static let title = Font(UIFont.maCustom("Manrope-SemiBold", size: 36, fallbackWeight: .semibold))
    static let question = Font(UIFont.maCustom("Manrope-SemiBold", size: 28, fallbackWeight: .semibold))
    static let lead = Font.custom("PlusJakartaSans-Regular", size: 21)
    static let body = Font.custom("PlusJakartaSans-Regular", size: 18)
    static let label = Font.custom("PlusJakartaSans-SemiBold", size: 17)
    static let caption = Font.custom("PlusJakartaSans-Medium", size: 15)
}

struct AppTutorialView: View {
    var onFinish: () -> Void = {}

    @AppStorage("tutorialSeen") private var seen = false

    @State private var page = 0
    @State private var probe = ProbeState()
    @State private var sample: TutorialSample?
    @State private var sampleReady = false
    @State private var cropRect: CGRect?
    @State private var draftRect: CGRect?
    @State private var selectedRows: Set<String> = []
    @State private var reasoningOpen = false
    @State private var cleanedUp = false

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasPencil: Bool { UIScribbleInteraction.isPencilInputExpected }

    /// The questions printed on the bundled sample paper, used when the scheme
    /// has not been read yet. They must match the sheet on screen — a panel
    /// listing Q1–Q3 beside a paper printed 1(a)–2(a) reads as a bug.
    private static let samplePaperRefs = ["1(a)", "1(b)", "1(c)", "2(a)"]
    private let pageCount = 3

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                scribblePage.tag(0)
                cropPage.tag(1)
                reasoningPage.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            footer
        }
        .background(MAColor.surface)
        .task { await buildSample() }
        .onDisappear { deleteSample() }
    }

    // MARK: 1 — Scribble, next to a real question

    private var scribblePage: some View {
        TutorialPage(
            title: "Write marks with your Pencil",
            lead: "Scribble turns what you write into text the moment the pen lifts. Turn it on, then prove it on the question below."
        ) {
            stepsCard

            Figure {
                HStack(alignment: .center, spacing: MASpace.lg) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Q3(b)")
                            .font(TFont.caption)
                            .foregroundStyle(MAColor.secondary)
                        Text("Solve 2x² − 7x + 3 = 0")
                            .font(TFont.question)
                            .foregroundStyle(MAColor.onSurface)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("3 marks")
                            .font(TFont.caption)
                            .foregroundStyle(MAColor.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ScoreTarget
                }
            }

            resultLine.padding(.top, MASpace.md)
        }
    }

    /// Three steps, one line each — the switch itself lives in Settings, so
    /// the only thing this card can do is name it precisely.
    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            stepRow(1, "Open **Settings**", "on this iPad")
            stepRow(2, "Tap **Apple Pencil**", nil)
            stepRow(3, "Turn on **Scribble**", nil)
        }
        .padding(MASpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MAColor.surfaceLowest, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.paperSeam, lineWidth: 1)
        }
    }

    private func stepRow(_ number: Int, _ title: LocalizedStringKey, _ tail: String?) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.maScore(13))
                .foregroundStyle(MAColor.onPrimary)
                .frame(width: 26, height: 26)
                .background(MAColor.primary, in: Circle())
            Text(title).font(TFont.body)
            if let tail {
                Text(tail).font(TFont.body).foregroundStyle(MAColor.secondary)
            }
        }
    }

    private var ScoreTarget: some View {
        ScribbleProbe(readout: $probe) { value in
            guard value.contains(where: \.isNumber) else { return }
            withAnimation(reduceMotion ? nil : MASpring.snap.animation) {
                probe.succeeded = true
            }
        }
        .frame(width: 168, height: 124)
        .accessibilityIdentifier("tutorialScribbleBox")
    }

    @ViewBuilder
    private var resultLine: some View {
        if probe.succeeded {
            Label("Scribble is on — that 2 landed in the box.", systemImage: "checkmark.circle.fill")
                .font(TFont.label)
                .foregroundStyle(MAInk.full)
        } else if probe.attempted {
            VStack(alignment: .leading, spacing: 3) {
                Text("Nothing arrived.")
                    .font(TFont.label)
                    .foregroundStyle(MAColor.warning)
                Text("Scribble looks off. Go back to the steps above, or carry on — you can still mark, the number is just read from the ink instead.")
                    .font(TFont.caption)
                    .foregroundStyle(MAColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(hasPencil
                 ? "Write a 2 in the box with your Pencil."
                 : "No Apple Pencil paired — you can skip this and test later.")
                .font(TFont.caption)
                .foregroundStyle(MAColor.secondary)
        }
    }

    // MARK: 2 — crop a question, then say what it answers

    private var cropPage: some View {
        TutorialPage(
            title: "Crop a question",
            lead: "Marking question by question needs to know where each question sits. Drag a box around one on this paper, then tick the rows it answers on the right.",
            // Wider than the other pages: the paper has to stay legible
            // beside the questions panel, and at 700 pt total the questions
            // print too small to aim at.
            wide: true
        ) {
            // The shape of the real crop screen: paper on the left, the
            // questions panel on the right. The panel is not decoration — the
            // second half of the job is naming what the rectangle covers.
            HStack(spacing: 0) {
                cropCanvas
                Rectangle()
                    .fill(MAColor.hairline)
                    .frame(width: 1)
                questionsPanel
                    .frame(width: 250)
                    .background(MAColor.surfaceLowest)
            }
            .frame(height: 500)
            .background(MAColor.surfaceLowest)
            .clipShape(RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                    .strokeBorder(MAColor.paperSeam, lineWidth: 1)
            }
            .maElevation(.card)

            statusLine.padding(.top, MASpace.md)
        }
    }

    /// The right-hand panel, read straight off `CropSetupView`: a heading, the
    /// instruction, then one tappable row per rubric question.
    private var questionsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Questions")
                    .font(.maLabelSM)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(MAColor.outline)
                Text(cropRect == nil
                     ? "Draw a rectangle, then tick the rows it answers."
                     : "Tick the rows inside this area.")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(MAColor.hairline).frame(height: 1)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(sample?.rubricRows ?? Self.samplePaperRefs, id: \.self) { row in
                        questionRow(row)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .scrollDisabled(true)
        }
    }

    private func questionRow(_ row: String) -> some View {
        let picked = selectedRows.contains(row)
        return Button {
            guard cropRect != nil else { return }
            if picked { selectedRows.remove(row) } else { selectedRows.insert(row) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(picked ? MAColor.primary : MAColor.outline)
                Text("Q\(row)")
                    .font(.maBodySM)
                    .foregroundStyle(cropRect == nil ? MAColor.outline : MAColor.onSurface)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(
                picked ? MAColor.primary.opacity(0.07) : .clear,
                in: RoundedRectangle(cornerRadius: MARadius.sm, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(cropRect == nil)
    }

    @ViewBuilder
    private var statusLine: some View {
        if !sampleReady {
            Text("Preparing the sample paper…")
                .font(.maCaption)
                .foregroundStyle(MAColor.secondary)
        } else if cropRect == nil {
            Text("Drag a box around one question — start anywhere on the paper.")
                .font(.maCaption)
                .foregroundStyle(MAColor.secondary)
        } else if selectedRows.isEmpty {
            Text("Now tick the questions that crop answers, on the right.")
                .font(.maCaption)
                .foregroundStyle(MAColor.secondary)
        } else {
            Label(
                "Every student's card will show exactly this, marked against \(selectedRows.sorted().joined(separator: ", ")).",
                systemImage: "checkmark.circle.fill"
            )
            .font(.maCaption)
            .foregroundStyle(MAInk.full)
        }
    }

    private var cropCanvas: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let image = sample?.pageImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // Anchored to the top: the questions are printed in the
                        // upper half, so that is the half worth showing large.
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .clipped()
                } else {
                    MAColor.surfaceLow
                }

                // Until they draw one themselves, a ghost hand draws it for
                // them, on a loop — the gesture is easier to copy than to read.
                if cropRect == nil {
                    GhostCropHint(animating: !reduceMotion)
                }

                // Everything outside the crop goes dim — the same reading the
                // crop screen gives: what is in the box is what will be carded.
                if let rect = effectiveCrop {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addRect(rect)
                    }
                    .fill(MAColor.primary.opacity(0.12), style: FillStyle(eoFill: true))

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MAColor.primary, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .overlay(alignment: .topLeading) {
                            if let picked = selectedRows.sorted().first {
                                Text("Q\(picked)")
                                    .font(TFont.caption)
                                    .foregroundStyle(MAColor.onPrimary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(MAColor.primary, in: Capsule())
                                    .offset(x: rect.minX + 6, y: rect.minY - 10)
                            }
                        }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        draftRect = Self.rect(from: value.startLocation, to: value.location, in: geo.size)
                    }
                    .onEnded { _ in
                        if let draft = draftRect, draft.width > 40, draft.height > 40 {
                            cropRect = draft
                            selectedRows = []
                        }
                        draftRect = nil
                    }
            )
        }
    }

    private var effectiveCrop: CGRect? { draftRect ?? cropRect }

    private static func rect(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect {
        let x = min(max(min(start.x, end.x), 0), size.width)
        let y = min(max(min(start.y, end.y), 0), size.height)
        let w = min(abs(end.x - start.x), size.width - x)
        let h = min(abs(end.y - start.y), size.height - y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: 3 — tap the mark, read the reasoning

    private var reasoningPage: some View {
        TutorialPage(
            title: "Tap a mark to see why",
            lead: "The AI's score sits in the box in red. Tap it and the reasoning behind that number opens — the criterion, the model answer, and what it read on the paper."
        ) {
            Figure {
                HStack(alignment: .top, spacing: MASpace.lg) {
                    VStack(spacing: MASpace.sm) {
                        Button {
                            withAnimation(reduceMotion ? nil : MASpring.snap.animation) {
                                reasoningOpen.toggle()
                            }
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(MAInk.pen.opacity(0.05))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(MAInk.pen.opacity(0.55), lineWidth: 1.5)
                                    }
                                Text("2/3")
                                    .font(.maScore(28))
                                    .foregroundStyle(MAInk.pen)
                            }
                            .frame(width: 124, height: 96)
                            .overlay {
                                if !reasoningOpen && !reduceMotion {
                                    GhostTapHint(cornerRadius: 11)
                                }
                            }
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Open the reasoning for question 3b")

                        Text(reasoningOpen ? "Tap to close" : "Tap the box")
                            .font(TFont.caption)
                            .foregroundStyle(MAColor.secondary)
                    }

                    if reasoningOpen {
                        reasoningCard
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if reasoningOpen {
                Text("Accept it, or write your own score in the box — the reasoning stays one tap away either way.")
                    .font(TFont.body)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .padding(.top, MASpace.md)
            }
        }
    }

    private var reasoningCard: some View {
        VStack(alignment: .leading, spacing: MASpace.sm) {
            HStack {
                Text("Q3(b)").font(TFont.label).foregroundStyle(MAColor.onSurface)
                Spacer()
                Text("2 / 3").font(.maScore(18)).foregroundStyle(MAColor.primary)
            }
            criterion("1M · correct method", "Used the quadratic formula with the right coefficients.")
            criterion("1A · correct value", "Answer reads 2.5; the scheme expects 2.4.")
            Text("Second sign slip — same as Q2(a).")
                .font(TFont.caption)
                .foregroundStyle(MAColor.secondary)
                .italic()
        }
        .padding(MASpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MAColor.surface, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
                .strokeBorder(MAColor.paperSeam, lineWidth: 1)
        }
    }

    private func criterion(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(TFont.caption).foregroundStyle(MAColor.primary)
            Text(body)
                .font(TFont.caption)
                .foregroundStyle(MAColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: MASpace.md) {
            HStack(spacing: 6) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? MAColor.primary : MAColor.outlineVariant)
                        .frame(width: index == page ? 18 : 6, height: 6)
                        .animation(reduceMotion ? nil : MASpring.snap.animation, value: page)
                }
            }
            .accessibilityHidden(true)

            HStack(spacing: MASpace.md) {
                if page > 0 {
                    Button("Back") {
                        withAnimation(reduceMotion ? nil : MASpring.default.animation) {
                            page = max(0, page - 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(TFont.label)
                    .foregroundStyle(MAColor.secondary)
                }

                Spacer()

                Button(page == pageCount - 1 ? "Start marking" : "Continue") {
                    if page == pageCount - 1 {
                        finish()
                    } else {
                        withAnimation(reduceMotion ? nil : MASpring.default.animation) {
                            page += 1
                        }
                    }
                }
                .buttonStyle(.pressable)
                .font(TFont.label)
                .foregroundStyle(MAColor.onPrimary)
                .padding(.horizontal, 28)
                .padding(.vertical, 15)
                .background(MAColor.primary, in: Capsule())
                .accessibilityIdentifier("tutorialPrimary")
            }
            .frame(maxWidth: 700)

            Button("Skip") { finish() }
                .buttonStyle(.plain)
                .font(TFont.caption)
                .foregroundStyle(MAColor.secondary)
        }
        .padding(.horizontal, MASpace.xl)
        .padding(.top, MASpace.md)
        .padding(.bottom, MASpace.lg)
    }

    // MARK: Sample lifecycle

    /// Built on open, deleted on close. The sample is the rehearsal props, not
    /// a document anyone keeps — a class called "Sample class" sitting in
    /// Documents a month later is litter.
    private func buildSample() async {
        guard sample == nil else { return }
        let folder = await DemoData.makeSamplePaper(in: modelContext, performOCR: false)
        guard let folder,
              let assignment = folder.assignments.first else {
            sampleReady = true
            return
        }
        // Crops are drawn on the BLANK paper — every student shares that
        // layout. Falling back to the student's filled page keeps the page
        // from being empty if the blank master is missing.
        let blank = assignment.blankPaperRelativePath.map(FileStorageManager.shared.resolve)
        let blankImage = blank
            .flatMap { try? PDFProcessingService.shared.rasterizePages(of: $0) }
            .flatMap(\.first)
        let studentImage = assignment.submissions
            .flatMap(\.pages)
            .sorted { $0.pageIndex < $1.pageIndex }
            .first
            .flatMap { PDFProcessingService.shared.loadPageImage(relativePath: $0.imageRelativePath) }
        let image = blankImage ?? studentImage

        let rows = assignment.questionSpecs
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.questionRef)

        sample = TutorialSample(
            folder: folder,
            pageImage: image,
            rubricRows: rows.isEmpty ? Self.samplePaperRefs : rows
        )
        sampleReady = true
    }

    private func finish() {
        seen = true
        deleteSample()
        onFinish()
        dismiss()
    }

    /// The class is deleted by UUID, not by the folder reference we happen to
    /// hold — so a launch-time sweep and this cleanup can never disagree about
    /// which class is the throwaway one.
    private func deleteSample() {
        guard !cleanedUp else { return }
        cleanedUp = true
        DemoData.discardSamplePaper(in: modelContext)
    }
}

// MARK: - Ghost hints
//
// Motion is the cheapest way to teach a gesture: a hand that keeps doing the
// thing until the teacher does it themselves. Both hints loop a single state
// value, which is what actually worked — a TimelineView inside the paged
// TabView rendered one frame and then sat still.

private struct GhostCropHint: View {
    var animating: Bool = true
    @State private var draw: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let progress = animating ? draw : 1
            let start = CGPoint(x: geo.size.width * 0.10, y: geo.size.height * 0.07)
            let end = CGPoint(x: geo.size.width * 0.88, y: geo.size.height * 0.30)
            let width = (end.x - start.x) * progress
            let height = (end.y - start.y) * progress
            let tip = CGPoint(x: start.x + width, y: start.y + height)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        MAColor.primary.opacity(0.32),
                        style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                    )
                    .frame(width: max(width, 1), height: max(height, 1))
                    .offset(x: start.x, y: start.y)

                Circle()
                    .fill(MAColor.primary.opacity(0.45))
                    .frame(width: 20, height: 20)
                    .position(tip)
                    .shadow(color: MAColor.primary.opacity(0.22), radius: 6)

                Text("drag")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.primary.opacity(0.5))
                    .offset(x: start.x + 8, y: start.y + 8)
                    .opacity(progress < 0.04 ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard animating else { return }
            draw = 0
            withAnimation(.easeInOut(duration: 1.9).repeatForever(autoreverses: false)) {
                draw = 1
            }
        }
    }
}

private struct GhostTapHint: View {
    var cornerRadius: CGFloat = 9
    @State private var beat: CGFloat = 0

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .stroke(MAInk.pen.opacity(0.42 * (1 - beat)), lineWidth: 2)
            .scaleEffect(1 + 0.14 * beat)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                    beat = 1
                }
            }
    }
}

// MARK: - Page frame

private struct TutorialPage<Content: View>: View {
    let title: String
    let lead: String
    /// Pages that hold a working surface take the screen's width; text-only
    /// pages stay narrow enough to read comfortably.
    var wide: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(TFont.title)
                    .foregroundStyle(MAColor.onSurface)
                Text(lead)
                    .font(TFont.lead)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, MASpace.sm)
                content.padding(.top, MASpace.lg)
            }
            .frame(maxWidth: 700)
            .padding(.horizontal, MASpace.xl)
            Spacer(minLength: 0)
        }
    }
}

private struct Figure<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(MASpace.lg)
            .frame(maxWidth: .infinity)
            .background(MAColor.surfaceLowest, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(MAColor.paperSeam, lineWidth: 1)
            }
            .maElevation(.card)
    }
}

private struct TutorialSample {
    let folder: ClassFolder
    let pageImage: UIImage?
    let rubricRows: [String]
}

// MARK: - Probe state

struct ProbeState {
    var succeeded = false
    var attempted = false
}

// MARK: - The test field

/// A text field with no keyboard, so the only way text can arrive is Scribble.
private struct ScribbleProbe: UIViewRepresentable {
    @Binding var readout: ProbeState
    let onText: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(readout: $readout, onText: onText)
    }

    func makeUIView(context: Context) -> ProbeField {
        let field = ProbeField()
        field.delegate = context.coordinator
        field.onPencilDown = {
            guard !context.coordinator.readout.wrappedValue.attempted else { return }
            context.coordinator.readout.wrappedValue.attempted = true
        }
        field.accessibilityLabel = "Write a number with your Pencil"
        // Focused from the start: Scribble writes into the focused field, and
        // no keyboard can appear because the input view is empty. Without
        // this the test could report "nothing arrived" on a device where
        // Scribble is on — a false negative is the one result this page must
        // never produce.
        DispatchQueue.main.async { field.becomeFirstResponder() }
        return field
    }

    func updateUIView(_ uiView: ProbeField, context: Context) {
        context.coordinator.readout = $readout
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var readout: Binding<ProbeState>
        let onText: (String) -> Void

        init(readout: Binding<ProbeState>, onText: @escaping (String) -> Void) {
            self.readout = readout
            self.onText = onText
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            DispatchQueue.main.async {
                self.onText(textField.text ?? "")
            }
            return true
        }
    }
}

/// A pencil-only target styled as the paper's score box: no keyboard, no
/// caret, red border, Manrope numerals.
private final class ProbeField: UITextField {
    var onPencilDown: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        inputView = UIView(frame: .zero)
        keyboardType = .numbersAndPunctuation
        // An empty input view still leaves the iPad's shortcut bar showing.
        // A box that only accepts a Pencil must not sprout a keyboard strip.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        textAlignment = .center
        font = UIFont.maCustom("Manrope-Bold", size: 42, fallbackWeight: .bold)
        let pen = UIColor(named: "AccentColor") ?? .systemRed
        textColor = pen
        // Ghosted "2/3": the box is never empty, so it reads as a score box
        // waiting for a mark rather than an unexplained blank square — and it
        // shows the format the teacher is meant to write.
        attributedPlaceholder = NSAttributedString(
            string: "2",
            attributes: [
                .foregroundColor: pen.withAlphaComponent(0.24),
                .font: UIFont.maCustom("Manrope-Bold", size: 40, fallbackWeight: .bold),
            ]
        )
        // A placeholder is measured with the field's own font, so at 42 pt a
        // three-character hint clipped to "2". Shrink-to-fit keeps the hint
        // intact without shrinking a real mark.
        adjustsFontSizeToFitWidth = true
        minimumFontSize = 22
        tintColor = .clear
        backgroundColor = .clear
        layer.borderWidth = 1.5
        layer.borderColor = (UIColor(named: "AccentColor") ?? .systemRed).withAlphaComponent(0.55).cgColor
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.first?.type == .pencil { onPencilDown?() }
        super.touchesBegan(touches, with: event)
    }

    override var canBecomeFirstResponder: Bool { true }
}

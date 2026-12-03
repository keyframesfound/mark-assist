import SwiftUI

/// A jump request for the feed: which section, and which mark to flash once
/// the scroll lands. The token makes repeats of the same jump distinct.
struct FeedJump: Equatable {
    let ref: String
    var studentID: UUID?
    var markID: UUID?
    let token: Int
}

/// Question-by-question mode, v3: one continuous scroll down the paper, a
/// section per question, and every student's answer to it stacked in a single
/// column.
///
/// The old screen walked one student's page per question, so marking 1(b) for
/// a class of thirty meant thirty pages of flipping. Here the teacher sees the
/// same question thirty times in a row — the comparison the marking actually
/// needs — with each answer cropped to the band that question occupies.
struct QuestionFeedView: View {
    @Environment(\.modelContext) private var modelContext
    let assignment: Assignment
    let students: [Submission]
    let specs: [QuestionSpec]
    let controller: CanvasToolController
    /// Feed magnification — driven by the toolbar's zoom chips and by a pinch.
    @Binding var zoom: CGFloat
    @Binding var currentRef: String?
    @Binding var jump: FeedJump?
    /// Bumped by the workspace whenever a highlight is added, moved or
    /// removed, so the cards pick the change up.
    var bookmarkEpoch: Int = 0
    let onStateChange: (Submission) -> Void
    let onMarkMoved: (Submission) -> Void
    /// Fresh ink in a crop — saved and re-exported on the paper's slow clock.
    var onInkChanged: (Submission) -> Void = { _ in }
    /// A score box was tapped — open this mark's reasoning in the sidebar.
    var onShowReasoning: (QuestionResult) -> Void = { _ in }
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    let onMoveBookmark: (BookmarkRect) -> Void
    let onEditNoteBookmark: (BookmarkRect) -> Void

    /// Bands keyed `submission|ref`. Absent until OCR has framed it, which is
    /// why every card falls back to an anchor-driven band immediately.
    @State private var bands: [String: CropBand] = [:]
    /// OCR lines per page, keyed like the bands. Cards use them to put the
    /// score box and mark in whichever margin is actually clear.
    @State private var pageBlocks: [String: [OCRTextBlock]] = [:]
    /// The vision pass's answer areas per page, keyed like the bands. Each
    /// card passes its own page's slice down so the crop can outline the
    /// answer and hang the AI's note off the writing. Empty under
    /// `-uiTesting`, which just leaves the old margin-only presentation.
    @State private var pageRegions: [String: [String: QuestionRegion]] = [:]
    @State private var flashedStudentID: UUID?
    @State private var flashedMarkID: UUID?
    @State private var flashToken = 0
    /// Zoom at the moment a pinch began, so the gesture scales from where the
    /// feed already is instead of jumping.
    @State private var pinchBase: CGFloat?
    /// Last measured feed width, and a debounce for re-anchoring after it
    /// changes (opening the reference drawer halves the column).
    @State private var feedWidth: CGFloat = 0
    @State private var widthTask: Task<Void, Never>?

    /// The one answer card being magnified, keyed by student + question. Zoom
    /// is a lens on that card rather than a scale for the whole feed: nothing
    /// above it re-flows, so the teacher keeps exactly the answer they pinched.
    @State private var zoomedCard: String?
    /// Where every laid-out card sits in the viewport right now — a pinch asks
    /// this which answer is under the fingers.
    ///
    /// Held in a reference box rather than in `@State`: the map moves on every
    /// scroll tick, and publishing it re-evaluated the whole feed — every card
    /// body, every slice — for geometry only the pinch lens ever reads.
    @State private var cardFrames = CardFrameBox()
    /// The feed's List frame in the screen space the cards are measured in.
    @State private var listFrame: CGRect = .zero

    private static let feedSpace = "questionFeed"
    private static let viewportSpace = "questionFeedViewport"

    var body: some View {
        // Derived once per pass: `sections` is rebuilt from the crops, and the
        // decided counts are read by every header and every chip.
        let sections = self.sections
        let decisions = decidedCounts(for: sections)

        VStack(spacing: 0) {
            chipRail(sections, decisions: decisions)
            Divider().overlay(MAColor.hairline)
            scroll(sections, decisions: decisions)
        }
        .coordinateSpace(name: Self.viewportSpace)
        .background(MAColor.surface)
        .task(id: prepareKey) { await prepareFeed() }
        .onAppear {
            // Refs are read by the bands, the region cache and every card
            // alike; folding stray symbols once on entry keeps them all
            // answering to the same key. Idempotent, and a no-op for plain
            // refs like `A1`.
            if QuestionRefRepair.repairSymbols(assignment) {
                try? modelContext.save()
            }
            // Fingers scroll the feed until a tool is picked, exactly like
            // the Full Paper screen. No crop has been inked yet, so undo must
            // not point at a paper canvas from the other mode.
            controller.canvas = nil
            controller.setPanMode(true)
        }
    }

    // MARK: Sections

    private func scroll(_ sections: [FeedSection], decisions: [String: Int]) -> some View {
        ScrollViewReader { proxy in
            List {
                // One question at a time. The teacher moves between sections
                // with the toolbar's Prev/Next and the chip rail; there is no
                // continuous scroll across the whole class any more, so only
                // this section's cards exist and only this section is prepared.
                ForEach(currentSection.map { [$0] } ?? []) { section in
                    Section {
                        ForEach(students) { student in
                            card(for: student, section: section)
                                // A card's own id (student + section) is what
                                // a sidebar jump scrolls to. Student ids alone
                                // repeat across sections, and a List cannot
                                // take duplicates.
                                .id(cardKey(student, section))
                                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(MAColor.surface)
                        }
                    } header: {
                        sectionHeader(section, decided: decisions[section.id] ?? 0)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(MAColor.surface)
            .coordinateSpace(name: Self.feedSpace)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: FeedFrameKey.self,
                        value: proxy.frame(in: .named(Self.viewportSpace))
                    )
                }
            }
            .onPreferenceChange(FeedFrameKey.self) { frame in
                if frame.width > 0, frame.height > 0, frame != listFrame {
                    listFrame = frame
                    reanchorIfWidthChanged(frame.width, proxy)
                }
            }
            .onPreferenceChange(CardFrameKey.self) { frames in
                cardFrames.publish(frames)
            }
            .onChange(of: jump?.token) { _, _ in
                performJump(proxy)
            }
            .onChange(of: zoom) { _, next in
                // The rail's chips have no fingers to tell them which card to
                // magnify, so they take the answer in the middle of the screen.
                if next <= 1.001 {
                    zoomedCard = nil
                } else if zoomedCard == nil {
                    zoomedCard = cardKey(under: UnitPoint(x: 0.5, y: 0.5)) ?? leadingCardKey(sections)
                }
            }
            .onChange(of: currentRef) { _, _ in
                // A different question means a different answer: the lens
                // follows the teacher instead of lingering behind them.
                guard zoomedCard != nil else { return }
                zoomedCard = nil
                if zoom > 1.001 { zoom = 1 }
            }
            .onAppear {
                currentRef = currentRef ?? specs.first?.questionRef
            }
            // Two fingers magnify the answer under them; one finger keeps
            // scrolling.
            .simultaneousGesture(feedPinch(sections: sections))
        }
    }

    /// Pinch magnifies the card under the fingers, at the scale the toolbar
    /// chips share. Only that answer grows, so the feed above it does not run
    /// away from the hand doing the pinching.
    private func feedPinch(sections: [FeedSection]) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchBase == nil {
                    pinchBase = zoom
                    if zoom <= 1.001, zoomedCard == nil {
                        zoomedCard = cardKey(under: value.startAnchor) ?? leadingCardKey(sections)
                    }
                }
                let base = pinchBase ?? zoom
                let next = min(max(base * value.magnification, 1), 2.5)
                if abs(next - zoom) > 0.005 {
                    zoom = next
                }
            }
            .onEnded { _ in
                pinchBase = nil
                if zoom <= 1.001 {
                    zoomedCard = nil
                }
            }
    }

    private func sectionHeader(_ section: FeedSection, decided: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(section.label)
                    .font(.maScore(13).monospacedDigit())
                    .foregroundStyle(MAColor.onPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(MAColor.primary, in: Capsule())

                Text(section.refs.joined(separator: " · "))
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text("\(Format.mark(section.totalMark)) marks")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)

                Text("\(decided) of \(students.count)")
                    .font(.maLabelSM.monospacedDigit())
                    .foregroundStyle(MAColor.onSecondaryContainer)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MAColor.secondaryContainer, in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MAColor.surface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MAColor.hairline)
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("questionSection-\(section.refs.first ?? section.label)")
    }

    /// The section header that is currently pinned under the chip rail.
    ///
    /// Only a header sitting at the top of the viewport counts: a header far
    /// above reports a large negative offset and must not pull the feed back
    /// to an earlier question while the lazy stack rebuilds.
    /// The section on screen: the one whose refs contain the current ref.
    private var currentSection: FeedSection? {
        let all = sections
        guard !all.isEmpty else { return nil }
        guard let ref = currentRef,
              let match = all.first(where: { $0.refs.contains(ref) })
        else { return all.first }
        return match
    }

    // MARK: Chip rail

    private func chipRail(_ sections: [FeedSection], decisions: [String: Int]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sections) { section in
                        chip(section, decided: decisions[section.id] ?? 0).id(section.id)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
            }
            .onChange(of: currentRef) { _, ref in
                guard let section = section(containing: ref, in: sections) else { return }
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    proxy.scrollTo(section.id, anchor: .center)
                }
            }
            .onAppear {
                guard let section = sections.first else { return }
                proxy.scrollTo(section.id, anchor: .center)
            }
        }
        .background(MAColor.surface)
        .accessibilityIdentifier("questionChips")
    }

    private func chip(_ section: FeedSection, decided: Int) -> some View {
        let selected = currentRef.map { section.refs.contains($0) } ?? false
        let complete = decided == students.count && !students.isEmpty
        return Button {
            requestJump(ref: section.refs.first ?? section.label, studentID: nil, markID: nil)
        } label: {
            HStack(spacing: 5) {
                if complete {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .black))
                }
                Text(section.label)
                    .font(.maLabelMD)
            }
            .foregroundStyle(selected ? MAColor.onPrimary : MAColor.onSurfaceVariant)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                selected ? MAColor.primary : MAColor.surfaceContainer,
                in: Capsule()
            )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("\(section.label), \(decided) of \(students.count) decided")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("questionChip-\(section.label)")
    }

    // MARK: Cards

    private func card(for student: Submission, section: FeedSection) -> some View {
        // Highlights belong to the page, so each slice shows the ones crossing
        // its band. Reading them here (and the epoch) keeps the overlays in
        // step with the sidebar and the Full Paper screen.
        _ = bookmarkEpoch
        let slices = answerSlices(for: student, section: section)
        let results = slices.flatMap(\.results)
        let isFlashed = flashedStudentID == student.id
        // A card's score boxes move when its page's OCR lands, so the card
        // holds its Scribble field still until every slice has its blocks.
        let geometrySettled = slices.allSatisfy(\.isGeometrySettled)

        return StudentAnswerCard(
            submission: student,
            refs: section.refs,
            totalMax: section.totalMark,
            slices: slices,
            showsComments: assignment.showsMarkLabels,
            showsAnswerAreas: assignment.showsAnswerAreas,
            isGeometrySettled: geometrySettled,
            flashToken: isFlashed ? flashToken : 0,
            flashedMarkID: isFlashed ? flashedMarkID : nil,
            controller: controller,
            zoom: zoomFor(student, section),
            onInkChanged: { onInkChanged(student) },
            // Ticks and crosses are drafting now: they settle nothing, so
            // the feed ignores the gesture entirely.
            onMarkGesture: { _, _ in },
            onWrittenMark: { ref, value in
                applyWritten(ref: ref, value, to: student, results: results)
            },
            onTickInkChanged: { _, emptiedBoxes in
                repairWrittenScores(
                    emptiedBoxes: emptiedBoxes,
                    for: student,
                    section: section
                )
            },
            onShowReasoning: onShowReasoning,
            onDragCommit: { onMarkMoved(student) },
            onCreateBookmark: { pageIndex, rect in
                onCreateBookmark(student, pageIndex, rect)
            },
            onDeleteBookmark: onDeleteBookmark,
            onMoveBookmark: onMoveBookmark,
            onEditNoteBookmark: onEditNoteBookmark
        )
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CardFrameKey.self,
                    value: [cardKey(student, section): proxy.frame(in: .named(Self.viewportSpace))]
                )
            }
        }
        // A pencil stroke on a card must never become a scroll: the lock
        // narrows the enclosing list's pan to fingers only.
        .background(PencilOnlyScrollLock())
    }

    /// The page slices this card shows.
    ///
    /// With the teacher's crops, the card is their rectangle: every row that
    /// rectangle covers is decided on the same picture, and a crop that runs
    /// over a page break contributes one slice per page. Without crops it is
    /// the old one-band-per-question card.
    private func answerSlices(for student: Submission, section: FeedSection) -> [AnswerSlice] {
        // Built once per card pass: the scans below used to walk a student's
        // results and pages again for every row and every segment.
        let byRef = resultsByRef(student)
        let pages = pagesByIndex(student)
        let marksByPage = bookmarksByPage(student)

        if let crop = section.crop {
            let segments = crop.orderedSegments
            // A result the AI filed on a page this crop does not cover still
            // belongs to the crop — dropping it is how a three-question area
            // showed two marks. Unplaced rows go on the first slice.
            let coveredPages = Set(segments.map(\.pageIndex))
            let orphanRefs = Set(section.refs.filter { ref in
                guard let result = byRef[ref] else { return false }
                return !coveredPages.contains(result.pageIndex)
            })
            return segments.compactMap { segment in
                guard let page = pages[segment.pageIndex] else { return nil }
                let isFirst = segment.pageIndex == segments.first?.pageIndex
                let results = student.results.filter { result in
                    guard section.refs.contains(result.questionRef) else { return false }
                    if result.pageIndex == page.pageIndex { return true }
                    return isFirst && orphanRefs.contains(result.questionRef)
                }
                // Every mark this slice decides needs its own box down the
                // margin. A three-question crop is often shorter than three
                // boxes, so the slice grows to fit them instead of squeezing
                // the boxes into each other.
                let band = segment.band.expandedToFit(boxCount: results.count, tickRows: true)
                let blocks = pageBlocks[pageKey(student, page.pageIndex)] ?? []
                let bookmarks = (marksByPage[page.pageIndex] ?? []).filter {
                    band.intersects(originY: $0.originY, rectHeight: $0.height)
                }
                return AnswerSlice(
                    id: "\(page.id.uuidString)#\(Int(segment.y * 10_000))",
                    page: page,
                    band: band,
                    results: results,
                    regions: pageRegions[pageKey(student, page.pageIndex)] ?? [:],
                    pageBlocks: blocks,
                    bookmarks: bookmarks,
                    // The key is written only once this page's OCR pass has
                    // run; an empty array still means loaded.
                    isGeometrySettled: pageBlocks[pageKey(student, page.pageIndex)] != nil
                )
            }
        }

        guard let spec = section.specs.first else { return [] }
        let index = byRef[spec.questionRef]?.pageIndex ?? spec.blankPageIndex
        guard let page = pages[index] else { return [] }
        let band = bands[bandKey(student, spec)]
            ?? fallbackBand(for: student, spec: spec)
        let results = student.results.filter {
            $0.questionRef == spec.questionRef && $0.pageIndex == page.pageIndex
        }
        let blocks = pageBlocks[pageKey(student, page.pageIndex)] ?? []
        let bookmarks = (marksByPage[page.pageIndex] ?? []).filter {
            band.intersects(originY: $0.originY, rectHeight: $0.height)
        }
        return [
            AnswerSlice(
                id: "\(page.id.uuidString)#\(spec.questionRef)",
                page: page,
                band: band,
                results: results,
                regions: pageRegions[pageKey(student, page.pageIndex)] ?? [:],
                pageBlocks: blocks,
                bookmarks: bookmarks,
                // Same key rule as the crop path: present means the OCR pass
                // has written this page.
                isGeometrySettled: pageBlocks[pageKey(student, page.pageIndex)] != nil
            )
        ]
    }

    // MARK: Sections

    /// A section is what the teacher marks in one pass: one of their crops in
    /// question-by-question mode, or one rubric row when no crops were drawn.
    private struct FeedSection: Identifiable {
        let id: String
        let label: String
        let refs: [String]
        let specs: [QuestionSpec]
        let crop: QuestionCrop?
        /// The marks those rows add up to. Computed once when the section is
        /// built: every card in the section reads it.
        let totalMark: Double

        init(
            id: String,
            label: String,
            refs: [String],
            specs: [QuestionSpec],
            crop: QuestionCrop?
        ) {
            self.id = id
            self.label = label
            self.refs = refs
            self.specs = specs
            self.crop = crop
            self.totalMark = specs.reduce(0) { $0 + $1.maxMark }
        }
    }

    private var sections: [FeedSection] {
        if assignment.usesCropFeed {
            return assignment.crops.map { crop in
                let refs = assignment.orderedRefs(for: crop)
                return FeedSection(
                    id: crop.id.uuidString,
                    label: crop.label,
                    refs: refs,
                    specs: refs.compactMap { ref in
                        specs.first { $0.questionRef == ref }
                    },
                    crop: crop
                )
            }
        }
        return specs.map { spec in
            FeedSection(
                id: spec.questionRef,
                label: spec.questionRef,
                refs: [spec.questionRef],
                specs: [spec],
                crop: nil
            )
        }
    }

    private func section(containing ref: String?, in sections: [FeedSection]) -> FeedSection? {
        guard let ref else { return sections.first }
        return sections.first { $0.refs.contains(ref) } ?? sections.first
    }

    // MARK: Zoom lens

    private func cardKey(_ student: Submission, _ section: FeedSection) -> String {
        "\(student.id.uuidString)|\(section.id)"
    }

    /// Only the card the pinch landed on carries the magnification; every
    /// other answer stays at its fit size.
    private func zoomFor(_ student: Submission, _ section: FeedSection) -> CGFloat {
        zoomedCard == cardKey(student, section) ? zoom : 1
    }

    /// Which answer sits under a point given as a fraction of the list.
    private func cardKey(under anchor: UnitPoint) -> String? {
        // Take any map the write gate is holding: a pinch wants the frames as
        // they are now, not as they were up to 100 ms ago.
        cardFrames.settle()
        let frames = cardFrames.frames
        let y = listFrame.minY + anchor.y * max(listFrame.height, 1)
        if let hit = frames.first(where: { $0.value.minY <= y && $0.value.maxY >= y }) {
            return hit.key
        }
        // Between two cards (a section header, the gap under the rail): the
        // nearest answer is still the one the teacher meant.
        return frames.min {
            abs($0.value.midY - y) < abs($1.value.midY - y)
        }?.key
    }

    /// The card to magnify when geometry hasn't caught up — the first answer
    /// of the section on screen. A chip tap that lands before the feed has
    /// measured itself still zooms something the teacher can see.
    private func leadingCardKey(_ sections: [FeedSection]) -> String? {
        guard let section = section(containing: currentRef, in: sections),
              let student = students.first
        else { return nil }
        return cardKey(student, section)
    }

    /// The mark a gesture belongs to.
    ///
    /// A card can now hold several questions. Ink lands near one answer line,
    /// so the nearest mark on the same picture is the one being decided — a
    /// tick beside 1(b)(ii) must not settle 1(b)(i).
    private func nearestResult(
        to point: CGPoint,
        in results: [QuestionResult]
    ) -> QuestionResult? {
        results.min {
            let left = hypot($0.anchorX - Double(point.x), $0.anchorY - Double(point.y))
            let right = hypot($1.anchorX - Double(point.x), $1.anchorY - Double(point.y))
            return left < right
        }
    }

    /// A written score whose ink was erased goes with it. Ticks are drafting,
    /// so there is no longer a count to repair.
    private func repairWrittenScores(
        emptiedBoxes: Set<String>,
        for student: Submission,
        section: FeedSection
    ) {
        var changed = false
        for ref in section.refs {
            guard let result = student.results.first(where: { $0.questionRef == ref }),
                  result.markedByNumber,
                  emptiedBoxes.contains(ref)
            else { continue }
            result.finalMark = 0
            result.state = .rejected
            result.markedByNumber = false
            result.markedByHand = true
            changed = true
        }
        if changed { onStateChange(student) }
    }

    private func applyWritten(
        ref: String,
        _ value: Double,
        to student: Submission,
        results: [QuestionResult]
    ) {
        guard let result = results.first(where: { $0.questionRef == ref }),
              MarkSettlement.applyWritten(value, to: result) != .ignored
        else { return }
        MAHaptic.fire(.success)
        onStateChange(student)
    }

    private func page(for student: Submission, spec: QuestionSpec) -> SubmissionPage? {
        let result = student.results.first { $0.questionRef == spec.questionRef }
        let index = result?.pageIndex ?? spec.blankPageIndex
        return student.pages.first { $0.pageIndex == index }
    }

    private func fallbackBand(for student: Submission, spec: QuestionSpec) -> CropBand {
        // A mark's anchor ends an answer; a rubric anchor starts a question.
        // The unlabelled band has to run the right way from it.
        if let result = student.results.first(where: { $0.questionRef == spec.questionRef }) {
            return CropBand.fallback(around: result.anchorY, meaning: .answerEnd)
        }
        return CropBand.fallback(around: spec.anchorY, meaning: .questionLine)
    }

    private func bandKey(_ student: Submission, _ spec: QuestionSpec) -> String {
        "\(student.id.uuidString)|\(spec.questionRef)"
    }

    /// The first result filed against each rubric row — the `first(where:)`
    /// scans this replaces, as a row is filed at most once.
    private func resultsByRef(_ student: Submission) -> [String: QuestionResult] {
        Dictionary(
            student.results.map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func pagesByIndex(_ student: Submission) -> [Int: SubmissionPage] {
        Dictionary(
            student.pages.map { ($0.pageIndex, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func bookmarksByPage(_ student: Submission) -> [Int: [BookmarkRect]] {
        Dictionary(
            student.bookmarks.map { ($0.pageIndex, [$0]) },
            uniquingKeysWith: { existing, next in existing + next }
        )
    }

    /// A student counts as done on a section only when every row it covers is
    /// decided — a crop of three questions is not finished with one tick.
    ///
    /// Built once per body pass and read by every header and chip, rather than
    /// walked again for each of them.
    private func decidedCounts(for sections: [FeedSection]) -> [String: Int] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(sections.count)
        for section in sections {
            counts[section.id] = 0
        }
        for student in students {
            let byRef = resultsByRef(student)
            for section in sections {
                let done = section.refs.allSatisfy { ref in
                    byRef[ref]?.hasDecidedMark == true
                }
                if done {
                    counts[section.id, default: 0] += 1
                }
            }
        }
        return counts
    }

    // MARK: Jumping + preparation

    private func requestJump(ref: String, studentID: UUID?, markID: UUID?) {
        MAHaptic.fire(.light)
        jump = FeedJump(
            ref: ref,
            studentID: studentID,
            markID: markID,
            token: (jump?.token ?? 0) + 1
        )
    }

    private func performJump(_ proxy: ScrollViewProxy) {
        guard let jump else { return }
        flashedStudentID = jump.studentID
        flashedMarkID = jump.markID
        flashToken += 1
        // Scroll first: writing the section back through the binding
        // re-renders the feed, and doing that in the same update can drop the
        // scroll request. The target is the section's `ForEach` identity —
        // the only ids a lazy stack can scroll to before it builds them.
        if let section = section(containing: jump.ref, in: sections) {
            // Land on the named student's answer when there is one, not just
            // on the section: with full-height crops the card a sidebar row
            // points at can sit well below the fold.
            if let studentID = jump.studentID,
               let student = students.first(where: { $0.id == studentID }) {
                proxy.scrollTo(cardKey(student, section), anchor: .top)
            } else {
                proxy.scrollTo(section.id, anchor: .top)
            }
        }
        let requested = jump.ref
        DispatchQueue.main.async {
            currentRef = requested
        }
    }

    /// Re-prepare whenever the class or the question on screen changes. The
    /// section is part of the key: paging to the next question prepares that
    /// question only.
    private var prepareKey: String {
        let refs = currentSection?.refs ?? specs.map(\.questionRef)
        return "\(students.count)|\(refs.joined(separator: ","))"
    }

    /// Frames the feed in two passes: OCR immediately, then the vision boxes
    /// as they arrive. The first pass is what the teacher sees on open; the
    /// second sharpens every crop without blocking the screen.
    private func prepareFeed() async {
        // Only the question on screen. Preparing the whole class here is what
        // made opening the feed — and every Prev/Next — read every page of
        // every paper before it could respond.
        let refs = currentSection?.refs ?? specs.map(\.questionRef)
        let cached = await loadRegions(refs: refs, onlyCached: true)
        await prepareBands(regions: cached, refs: refs)

        let complete = await loadRegions(refs: refs, onlyCached: false)
        guard complete != cached else { return }
        await prepareBands(regions: complete, refs: refs)
    }

    /// Cached boxes for every page, or — on the second pass — a bounded
    /// detection run for the pages that have none yet.
    private func loadRegions(
        refs: [String],
        onlyCached: Bool
    ) async -> [String: [String: QuestionRegion]] {
        var result: [String: [String: QuestionRegion]] = [:]
        var pending: [(key: String, pageID: UUID, pageIndex: Int, image: String, refs: [String])] = []

        // One page per ref, not every page of every paper: the section on
        // screen needs the pages its questions are printed on and nothing
        // else. The rubric decides which page that is, and a page is only
        // asked about the refs it prints — the model answers about a question
        // from another page all too readily when it is given the chance.
        var refsByPage: [String: [String]] = [:]
        var pagesByKey: [String: SubmissionPage] = [:]
        var order: [String] = []
        for student in students {
            for ref in refs {
                guard let spec = specs.first(where: { $0.questionRef == ref }),
                      let page = student.pages.first(where: { $0.pageIndex == spec.blankPageIndex })
                else { continue }
                let key = pageKey(student, page.pageIndex)
                if pagesByKey[key] == nil {
                    pagesByKey[key] = page
                    order.append(key)
                }
                refsByPage[key, default: []].append(ref)
            }
        }

        for key in order {
            guard let page = pagesByKey[key], let pageRefs = refsByPage[key] else { continue }
            if let regions = await PageRegionStore.shared.cachedRegions(
                pageID: page.id,
                refs: pageRefs
            ) {
                result[key] = regions
            } else if !onlyCached {
                pending.append((key, page.id, page.pageIndex, page.imageRelativePath, pageRefs))
            }
        }

        guard !onlyCached, !pending.isEmpty else { return result }

        // Three at a time: a class of thirty pages should not put thirty
        // vision requests on the wire at once.
        var index = 0
        while index < pending.count {
            let batch = Array(pending[index..<min(index + 3, pending.count)])
            index += batch.count
            await withTaskGroup(of: (String, [String: QuestionRegion]?).self) { group in
                for item in batch {
                    group.addTask {
                        let regions = await PageRegionStore.shared.regions(
                            pageID: item.pageID,
                            pageIndex: item.pageIndex,
                            imageRelativePath: item.image,
                            refs: item.refs
                        )
                        return (item.key, regions)
                    }
                }
                for await (key, regions) in group {
                    if let regions { result[key] = regions }
                }
            }
        }
        return result
    }

    /// Frames every band, starting with the section on screen.
    ///
    /// Anchors are repaired first (marks the AI dropped in empty space would
    /// otherwise frame the crop around nothing), then each page's OCR lines
    /// are read — from disk when the import saved them, recognised once when
    /// it did not.
    ///
    /// The answer space is measured from the papers that carry a mark, then
    /// every other paper is registered onto that measurement: where *their*
    /// script prints the question's number tells us how far their page is
    /// shifted. A student who left the question blank therefore gets the same
    /// row of the page as their classmates — their answer space, empty —
    /// instead of a crop framed around a guessed spot. When the vision pass
    /// has boxes for the page, those take precedence.
    private func prepareBands(
        regions: [String: [String: QuestionRegion]],
        refs: [String]
    ) async {
        // Publish the boxes before any band is built: the cards read this
        // dictionary for their answer regions, and the second (detection)
        // pass replaces the cached entries page by page.
        var mergedRegions = pageRegions
        mergedRegions.merge(regions) { _, new in new }
        if mergedRegions != pageRegions {
            pageRegions = mergedRegions
        }

        // The section's rows only. Everything below — anchors, OCR blocks,
        // reference positions, bands — used to run for the whole taxonomy.
        let sectionSpecs = specs
            .filter { refs.contains($0.questionRef) }
            .sorted { $0.sortOrder < $1.sortOrder }
        for student in students {
            await AnchorPlacementService.repairAnchors(for: student)
            guard !Task.isCancelled else { return }
            var byPage: [Int: [String: QuestionRegion]] = [:]
            for page in student.pages {
                if let pageRegions = regions[pageKey(student, page.pageIndex)] {
                    byPage[page.pageIndex] = pageRegions
                }
            }
            if QuestionRegionAnchoring.apply(byPage, to: student) {
                onMarkMoved(student)
            }
        }

        // One OCR read per page this section needs, shared by every question
        // printed on it.
        var blocksByPage: [String: [OCRTextBlock]] = [:]
        var neededPages: [String: SubmissionPage] = [:]
        for student in students {
            for spec in sectionSpecs {
                guard let page = page(for: student, spec: spec) else { continue }
                neededPages[pageKey(student, page.pageIndex)] = page
            }
        }
        for (key, page) in neededPages {
            blocksByPage[key] = await PageOCRStore.shared.blocks(for: page)
        }
        func blocks(_ student: Submission, _ spec: QuestionSpec) -> [OCRTextBlock] {
            guard let page = page(for: student, spec: spec) else { return [] }
            return blocksByPage[pageKey(student, page.pageIndex)] ?? []
        }
        if pageBlocks != blocksByPage {
            pageBlocks = blocksByPage
        }

        // Where the marked papers put each answer, and where they print the
        // question's own number. Both are needed to register an unmarked
        // paper against them.
        var referenceAnchor: [String: Double] = [:]
        var referenceLabel: [String: Double] = [:]
        for spec in sectionSpecs {
            for student in students {
                guard let result = student.results.first(where: { $0.questionRef == spec.questionRef })
                else { continue }
                referenceAnchor[spec.questionRef] = result.anchorY
                referenceLabel[spec.questionRef] = labelY(for: spec, in: blocks(student, spec))
                break
            }
        }

        /// How far this paper's printing of the question sits from the paper
        /// the answer positions were measured on. Zero when either number
        /// line is missing — the reference position then stands.
        func shift(for student: Submission, _ spec: QuestionSpec, _ paperBlocks: [OCRTextBlock]) -> Double {
            guard let own = labelY(for: spec, in: paperBlocks),
                  let reference = referenceLabel[spec.questionRef]
            else { return 0 }
            return own - reference
        }

        for spec in sectionSpecs {
            // Frame the whole section before publishing any of it: a card
            // changing height under the teacher's finger is what makes a
            // class-wide scroll feel unstable.
            var section: [(key: String, band: CropBand)] = []
            for student in students {
                guard let page = page(for: student, spec: spec) else { continue }
                let paperBlocks = blocks(student, spec)
                let paperShift = shift(for: student, spec, paperBlocks)
                let result = student.results.first { $0.questionRef == spec.questionRef }
                let anchorY = result?.anchorY
                    ?? (referenceAnchor[spec.questionRef] ?? spec.anchorY) + paperShift

                // Neighbouring questions on the same page bound the band. A
                // question this paper never marked falls back to where the
                // marked papers put it, shifted onto this paper.
                let siblings: [Double] = specs
                    .filter { $0.id != spec.id && $0.blankPageIndex == spec.blankPageIndex }
                    .map { sibling in
                        student.results.first { $0.questionRef == sibling.questionRef }?.anchorY
                            ?? (referenceAnchor[sibling.questionRef] ?? sibling.anchorY) + paperShift
                    }

                let pageRegions = regions[pageKey(student, page.pageIndex)]
                let pageRegionList: [QuestionRegion] = pageRegions.map { Array($0.values) } ?? []
                let band: CropBand
                if let region = pageRegions?[spec.questionRef] {
                    band = CropBandCalculator.band(
                        for: region,
                        nextQuestionTop: CropBandCalculator.nextQuestionTop(
                            for: spec.questionRef,
                            in: pageRegionList
                        )
                    )
                } else {
                    band = CropBandCalculator.band(
                        for: spec.questionRef,
                        anchorY: anchorY,
                        otherAnchorsOnPage: siblings,
                        blocks: paperBlocks
                    )
                }
                section.append((bandKey(student, spec), band))
            }
            guard !section.isEmpty else { continue }
            var updated = bands
            for item in section {
                updated[item.key] = item.band
            }
            if updated != bands { bands = updated }
        }
    }

    private func pageKey(_ student: Submission, _ pageIndex: Int) -> String {
        "\(student.id.uuidString)#\(pageIndex)"
    }

    /// The y of this paper's printed line for `spec`, if the recogniser
    /// found one.
    private func labelY(for spec: QuestionSpec, in blocks: [OCRTextBlock]) -> Double? {
        let variants = CropBandCalculator.refVariants(for: spec.questionRef)
        return blocks
            .filter { CropBandCalculator.matches($0.text, variants: variants) }
            .map(\.y)
            .min()
    }

    private func sectionID(_ ref: String) -> String? {
        sections.first { $0.refs.contains(ref) }?.id
    }

    /// The feed's column changes width when the reference drawer opens, and
    /// every crop scales with it — the same scroll offset would land on a
    /// different question. Re-anchor on the section that was in view once the
    /// width settles.
    private func reanchorIfWidthChanged(_ width: CGFloat, _ proxy: ScrollViewProxy) {
        guard abs(width - feedWidth) > 20 else { return }
        feedWidth = width
        let ref = currentRef
        widthTask?.cancel()
        widthTask = Task {
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let ref, let id = sectionID(ref) else { return }
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }

    /// Sections from the one in view onwards, then the rest — so the visible
    /// part of the class is framed before the parts nobody has scrolled to.
}

/// Each visible section header reports where it sits in the feed's coordinate
/// space; the current section is the one that last crossed the top.

/// The feed's List frame in the screen space its cards are measured in —
/// opening the drawer changes the width, and the crop heights go with it.
private struct FeedFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0, next.height > 0 { value = next }
    }
}

/// Every laid-out answer card, positioned in the viewport. Read by the pinch
/// lens to find the answer under the fingers.
///
/// Deliberately not view state: the map changes on every scroll tick, and
/// publishing it re-evaluated every card body for geometry only a pinch reads.
/// Writes are de-duplicated and gated to ~10 Hz — plenty for a lens.
private final class CardFrameBox {
    private(set) var frames: [String: CGRect] = [:]
    /// A map the gate held back, so a pinch can still take the frames as they
    /// are now instead of as they were up to 100 ms ago.
    private var pending: [String: CGRect]?
    private var lastWrite: CFAbsoluteTime = 0

    private static let interval: CFAbsoluteTime = 0.1

    func publish(_ incoming: [String: CGRect]) {
        guard incoming != frames else { return }
        guard CFAbsoluteTimeGetCurrent() - lastWrite >= Self.interval else {
            pending = incoming
            return
        }
        take(incoming)
    }

    /// Adopt the freshest map the gate is holding, if any.
    func settle() {
        guard let pending else { return }
        take(pending)
    }

    private func take(_ next: [String: CGRect]) {
        frames = next
        pending = nil
        lastWrite = CFAbsoluteTimeGetCurrent()
    }
}

/// Every laid-out answer card, positioned in the viewport. A pinch reads this
/// to find the answer under the fingers.
private struct CardFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

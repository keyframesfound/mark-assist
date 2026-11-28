import PDFKit
import SwiftUI

/// The left-hand reference sidebar. Tab one jumps between the AI's marks —
/// question by question; tab two lists the teacher's review highlights with
/// the note saying why each area was flagged; tab three shows the marking
/// scheme PDF. A drag handle in the workspace resizes it: widen the sidebar
/// and the paper shrinks.
/// Asks the sidebar to open a particular mark's reasoning. The token makes
/// tapping the same box twice re-open and re-scroll to the same row.
struct SidebarFocus: Equatable {
    let resultID: UUID
    let token: Int
}

struct ReferenceSidebar: View {
    enum Tab: String, CaseIterable, Identifiable {
        case markings = "Markings"
        case highlights = "Highlights"
        case scheme = "Scheme"

        var id: String { rawValue }
    }

    let results: [QuestionResult]
    let specs: [QuestionSpec]
    let bookmarks: [BookmarkRect]
    let schemeURL: URL?
    /// Set by the question feed: the sidebar then lists one question across
    /// the class, titled by student instead of by question ref.
    var questionContext: String? = nil
    /// A score box was tapped — open this mark's reasoning, wherever the
    /// sidebar is scrolled.
    var focus: SidebarFocus? = nil
    /// Jump to a question — the page it lives on, scrolled so the mark sits
    /// at the top of the viewport.
    let onJump: (QuestionResult) -> Void
    let onJumpToBookmark: (BookmarkRect) -> Void
    let onClose: () -> Void

    @State private var tab: Tab = .markings
    /// Questions whose mark reasoning is expanded.
    @State private var expanded: Set<UUID> = []
    /// The focus token already applied — a status refresh must not yank the
    /// list back to the same row.
    @State private var appliedFocusToken = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(MAColor.hairline)
            Group {
                switch tab {
                case .markings: questionsList
                case .highlights: highlightsList
                case .scheme: schemeViewer
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MAColor.surfaceLowest)
        .clipShape(RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(MAColor.outlineVariant.opacity(0.35), lineWidth: 0.5)
        }
        .padding(.vertical, 10)
        .padding(.leading, 10)
        // A box tap always means "show the mark's reasoning", even when the
        // teacher last left the sidebar on Highlights or Scheme. Switching
        // here mounts the mark list; its own onAppear does the expanding.
        .onChange(of: focus) { _, new in
            if new != nil { tab = .markings }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            // A hand-rolled tab strip, not a system segmented Picker: the
            // system control refuses to compress below its title widths, so
            // a wide drawer pushed the ✕ off the panel's edge. These segments
            // share the space evenly and shrink with it.
            HStack(spacing: 2) {
                ForEach(Tab.allCases) { item in
                    tabButton(item)
                }
            }
            .padding(3)
            .background(
                MAColor.surfaceContainer,
                in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
            )
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("referenceSidebarTabs")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Hide reference sidebar")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func tabButton(_ item: Tab) -> some View {
        let selected = tab == item
        return Button {
            guard !selected else { return }
            MAHaptic.fire(.light)
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                tab = item
            }
        } label: {
            Text(item.rawValue)
                .font(.maLabelSM)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(selected ? MAColor.onSurface : MAColor.onSurfaceVariant)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(
                    selected ? MAColor.surfaceLowest : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: AI marks — jump question to question

    private var questionsList: some View {
        Group {
            if results.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checklist")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(MAColor.outline)
                    Text("No marks yet")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text("Once this paper is marked, every question appears here so you can jump straight to its mark.")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                ScrollViewReader { proxy in
                List {
                    if let questionContext {
                        HStack(spacing: 6) {
                            Text(questionContext)
                                .font(.maLabelSM)
                                .foregroundStyle(MAColor.onSurfaceVariant)
                            Spacer(minLength: 0)
                        }
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("sidebarQuestionContext")
                    }
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        VStack(alignment: .leading, spacing: 8) {
                            if showGroupHeader(at: index) {
                                groupHeader(for: result)
                            }
                            Button {
                                MAHaptic.fire(.light)
                                if expanded.contains(result.id) {
                                    // Second tap on the same row folds it away
                                    // again — the chevron is a toggle, not a
                                    // one-way door.
                                    withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                                        _ = expanded.remove(result.id)
                                    }
                                } else {
                                    onJump(result)
                                    withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                                        _ = expanded.insert(result.id)
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(tint(for: result).opacity(0.14))
                                            .frame(width: 36, height: 36)
                                        badge(for: result)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(rowTitle(for: result))
                                                .font(.maLabelMD)
                                                .foregroundStyle(MAColor.onSurface)
                                                .lineLimit(1)
                                            Text(markText(for: result))
                                                .font(.maScore(13).monospacedDigit())
                                                .foregroundStyle(tint(for: result))
                                        }
                                        HStack(spacing: 5) {
                                            if result.state == .suggested {
                                                Text("AI")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(MAColor.onPrimary)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(MAInk.ai, in: Capsule())
                                            }
                                            Text("Page \(result.pageIndex + 1)")
                                                .font(.maCaption)
                                                .foregroundStyle(MAColor.onSurfaceVariant)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: expanded.contains(result.id) ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(MAColor.outline)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(rowIdentifier(for: result))

                            if expanded.contains(result.id) {
                                reasoningPanel(for: result)
                                    .padding(.leading, 46)
                                    .padding(.bottom, 2)
                                    .accessibilityIdentifier("reasoning-\(QuestionRef.display(result.questionRef))")
                            }
                        }
                        .padding(.vertical, 3)
                        .id(result.id)
                    }
                }
                .listStyle(.plain)
                .onAppear { applyFocus(focus, proxy: proxy) }
                .onChange(of: focus) { _, new in applyFocus(new, proxy: proxy) }
                .onChange(of: results.map(\.id)) { _, _ in
                    // In the feed the focused mark only appears after the
                    // section switches to its question.
                    applyFocus(focus, proxy: proxy)
                }
                }
            }
        }
    }

    /// Opens the tapped mark's row and scrolls it into view. Only a new token
    /// moves the list, so the reasoning stays put while the teacher works.
    ///
    /// It opens THAT mark and closes the others: the row list was accumulating
    /// expanded panels, so tapping a second box left the first one open above
    /// it and the new reasoning sat off the bottom of the panel, looking as
    /// though the tap had done nothing.
    private func applyFocus(_ focus: SidebarFocus?, proxy: ScrollViewProxy) {
        guard let focus,
              focus.token != appliedFocusToken,
              let result = results.first(where: { $0.id == focus.resultID })
        else { return }
        appliedFocusToken = focus.token
        tab = .markings
        withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
            expanded = [result.id]
        }
        // The row heights settle as the previous panel closes, so the scroll
        // waits for the new layout instead of aiming at the old one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                proxy.scrollTo(result.id, anchor: .center)
            }
        }
    }

    private func rowTitle(for result: QuestionResult) -> String {
        guard questionContext != nil else { return QuestionRef.display(result.questionRef) }
        return result.submission?.studentName ?? QuestionRef.display(result.questionRef)
    }

    private func rowIdentifier(for result: QuestionResult) -> String {
        guard questionContext != nil else { return "sidebarMark-\(QuestionRef.display(result.questionRef))" }
        return "sidebarMark-\(QuestionRef.display(result.questionRef))-\(result.submission?.studentName ?? "")"
    }

    /// Decision-first grouping: the rows a teacher still has to touch come
    /// before the ones already settled.
    private func rank(of result: QuestionResult) -> Int {
        switch result.state {
        case .suggested: return 0
        case .rejected: return result.markedByHand ? 3 : 1
        case .confirmed: return 2
        }
    }

    private func showGroupHeader(at index: Int) -> Bool {
        guard questionContext != nil else { return false }
        guard index > 0 else { return true }
        return rank(of: results[index]) != rank(of: results[index - 1])
    }

    private func groupTitle(for result: QuestionResult) -> String {
        switch result.state {
        case .suggested: return "Needs decision"
        case .confirmed: return "Confirmed"
        case .rejected: return result.markedByHand ? "Rejected" : "Declined, awaiting a mark"
        }
    }

    private func groupHeader(for result: QuestionResult) -> some View {
        Text(groupTitle(for: result))
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(MAColor.onSurfaceVariant)
            .padding(.top, 4)
            .accessibilityIdentifier("sidebarGroup-\(groupTitle(for: result))")
    }

    /// The row's colour is the mark's own verdict — green at full marks, red
    /// with marks, grey at zero — never an approval tick or cross.
    private func tint(for result: QuestionResult) -> Color {
        switch result.state {
        case .suggested: MAInk.ai
        case .confirmed: MAInk.score(result.finalMark, of: result.maxMark)
        case .rejected:
            result.markedByHand
                ? MAInk.score(result.finalMark, of: result.maxMark)
                : MAColor.outline
        }
    }

    /// The leading cell says what the row is, without a verdict glyph: the
    /// mark itself once decided, the AI sparkle while a decision is pending,
    /// a dash for a declined suggestion the teacher still has to mark.
    @ViewBuilder
    private func badge(for result: QuestionResult) -> some View {
        switch result.state {
        case .suggested:
            Image(systemName: "sparkles")
                .font(.caption.weight(.bold))
                .foregroundStyle(tint(for: result))
        case .rejected where !result.markedByHand:
            Image(systemName: "minus")
                .font(.caption.weight(.bold))
                .foregroundStyle(tint(for: result))
        case .confirmed, .rejected:
            Text(Format.mark(result.finalMark))
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(tint(for: result))
        }
    }

    private func markText(for result: QuestionResult) -> String {
        if result.state == .rejected && !result.markedByHand {
            return "– / \(Format.mark(result.maxMark))"
        }
        let value = result.state == .suggested ? result.aiMark : result.finalMark
        return "\(Format.mark(value)) / \(Format.mark(result.maxMark))"
    }

    // MARK: Reasoning

    @ViewBuilder
    private func reasoningPanel(for result: QuestionResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Reasoning")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MAColor.onSurfaceVariant)
                Spacer(minLength: 4)
                Button {
                    MAHaptic.fire(.light)
                    withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                        _ = expanded.remove(result.id)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .frame(width: 22, height: 22)
                        .background(MAColor.surfaceContainer, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close reasoning")
            }

            if !result.aiFeedback.isEmpty {
                reasoningBlock(title: "AI reasoning", body: result.aiFeedback)
            }
            if !result.teacherFeedback.isEmpty {
                reasoningBlock(title: "Your note", body: result.teacherFeedback)
            }
            if let spec = spec(for: result) {
                if !spec.markingCriteria.isEmpty {
                    reasoningBlock(title: "Marking criteria", body: spec.markingCriteria)
                }
                if !spec.modelAnswer.isEmpty {
                    reasoningBlock(title: "Model answer", body: spec.modelAnswer)
                }
            }

            HStack(spacing: 6) {
                Text(stateLabel(for: result))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint(for: result))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint(for: result).opacity(0.12), in: Capsule())
                Text("\(result.confidence.rawValue.capitalized) confidence")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.onSurfaceVariant)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MAColor.surfaceContainer.opacity(0.6),
            in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous)
        )
    }

    private func reasoningBlock(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
            Text(body)
                .font(.maBodySM)
                .foregroundStyle(MAColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stateLabel(for result: QuestionResult) -> String {
        switch result.state {
        case .suggested: "Suggested"
        case .confirmed: "Confirmed"
        case .rejected: result.markedByHand ? "Marked by hand" : "Declined"
        }
    }

    private func spec(for result: QuestionResult) -> QuestionSpec? {
        if let id = result.questionSpecId, let match = specs.first(where: { $0.id == id }) {
            return match
        }
        return specs.first { $0.questionRef == result.questionRef }
    }

    // MARK: Highlights — the areas the teacher flagged, with their reasons

    private var highlightsList: some View {
        Group {
            if bookmarks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(MAColor.outline)
                    Text("No highlights yet")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text("Pick the highlight tool and draw over an area with the Pencil. Tap a tag, or type a reason, and it shows up here.")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                List {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            MAHaptic.fire(.light)
                            onJumpToBookmark(bookmark)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                highlightThumbnail(bookmark)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text("Page \(bookmark.pageIndex + 1)")
                                            .font(.maLabelMD)
                                            .foregroundStyle(MAColor.onSurface)
                                        Text("Highlight")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(MABookmark.ink)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(MABookmark.fill, in: Capsule())
                                    }
                                    Text(bookmark.note.isEmpty ? "No reason noted" : bookmark.note)
                                        .font(.maBodySM)
                                        .foregroundStyle(bookmark.note.isEmpty ? MAColor.outline : MAColor.onSurfaceVariant)
                                        .lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(MAColor.outline)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "Highlight on page \(bookmark.pageIndex + 1): \(bookmark.note.isEmpty ? "no reason noted" : bookmark.note)"
                        )
                        .accessibilityIdentifier("sidebarHighlight-\(bookmark.pageIndex)")
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    /// A page thumbnail with the highlighted region drawn in place — the
    /// teacher sees which part of the page the reason belongs to, not just
    /// the note text.
    private func highlightThumbnail(_ bookmark: BookmarkRect) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MAColor.surfaceContainer)
            if let page = page(for: bookmark),
               let image = PDFProcessingService.shared.loadPageImage(relativePath: page.imageRelativePath) {
                GeometryReader { geo in
                    let scale = min(
                        geo.size.width / max(page.width, 1),
                        geo.size.height / max(page.height, 1)
                    )
                    let drawn = CGSize(width: page.width * scale, height: page.height * scale)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(MABookmark.fill)
                            .overlay {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .strokeBorder(MABookmark.ink, lineWidth: 0.8)
                            }
                            .frame(
                                width: max(bookmark.width * drawn.width, 2),
                                height: max(bookmark.height * drawn.height, 2)
                            )
                            .offset(
                                x: (geo.size.width - drawn.width) / 2 + bookmark.originX * drawn.width,
                                y: (geo.size.height - drawn.height) / 2 + bookmark.originY * drawn.height
                            )
                    }
                }
            } else {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MABookmark.ink)
            }
        }
        .frame(width: 36, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MAColor.hairline, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private func page(for bookmark: BookmarkRect) -> SubmissionPage? {
        bookmark.submission?.pages.first { $0.pageIndex == bookmark.pageIndex }
    }

    // MARK: Scheme

    private var schemeViewer: some View {
        Group {
            if let schemeURL {
                SchemePDFView(url: schemeURL)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(MAColor.outline)
                    Text("No marking scheme")
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text("This assignment has no scheme PDF attached.")
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
        }
    }
}

/// The scheme stays a real PDF so it can be panned and zoomed inside the
/// sidebar instead of being flattened to static images.
private struct SchemePDFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
        }
    }
}

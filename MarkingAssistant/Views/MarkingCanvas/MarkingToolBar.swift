import PencilKit
import SwiftUI
import UIKit

/// The floating marking rail.
///
/// Modelled on the iPad note apps teachers already use: each tool is a large
/// icon-over-label cell, and related controls live in their own rounded panel
/// rather than one long strip of 36-point dots. Bigger targets matter here —
/// a teacher picks a tool mid-sentence, with the Pencil already in hand, and
/// the old colour dots were easy to miss and easy to hit twice.
///
/// Layout, left to right: scroll/everyday tools panel, highlights panel, page
/// pager, zoom, undo/redo. The rail scrolls horizontally only when the screen
/// is too narrow for all of it (drawer open in portrait), so no panel is ever
/// cut off.
struct MarkingToolBar: View {
    @ObservedObject var controller: CanvasToolController
    var pageCount: Int = 0
    var visiblePage: Int = 0
    var zoomPercent: Int = 100
    var onGotoPage: (Int) -> Void = { _ in }
    /// The feed has no page stack; its zoom magnifies the answer crops.
    var onZoomIn: (() -> Void)? = nil
    var onZoomOut: (() -> Void)? = nil
    /// Highlights are drawn on a student's page, so the tool works in both
    /// marking modes — in the feed, the crop names the page.
    var bookmarksEnabled: Bool = true
    /// Legacy switch for a strip without navigation. Both marking surfaces
    /// now share the full rail (pager, zoom, ink tools).
    var showsNavigation: Bool = true
    /// Points the rail may use. The workspace knows this exactly — it already
    /// subtracts the reference drawer — so the toolbar never has to guess from
    /// its own ideal size (a guess that drew the wide rail under the drawer).
    var availableWidth: CGFloat = 1000

    @State private var canUndo = false
    @State private var canRedo = false
    /// The rail rises in from the bottom when the workspace opens.
    @State private var appeared = false
    /// The Add / Edit chooser behind the highlight cell.
    @State private var bookmarkChooserPresented = false
    /// The pen in hand whose colour and nib are being edited.
    @State private var styleTool: MarkingTool?

    /// Ink input is live only when neither scroll nor bookmark mode holds it.
    private var inkActive: Bool {
        !controller.isPanMode && !controller.isBookmarkToolActive
    }

    /// Side of a tool cell's tap area. Comfortably above the 44-point minimum,
    /// so a hurried Pencil tap lands.
    private let cell: CGFloat = 46

    var body: some View {
        Group {
            if availableWidth >= Self.oneRowWidth {
                rail
            } else if availableWidth >= Self.twoRowWidth {
                // With the drawer open in portrait the screen is roughly half
                // as wide as the rail: two rows keep every control visible and
                // full-size instead of hiding undo behind a scroll.
                stackedRail
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    rail
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity)
        // Anchored to the rail itself, not to a cell inside the horizontal
        // ScrollView: a popover on the scrolling content never presented.
        .popover(item: $styleTool) { tool in
            toolOptions(tool)
        }
        // The highlight chooser lives here for the same reason. Its arrow
        // goes on top so the chooser opens *below* the rail: the rail sits at
        // the top of the screen, and a chooser placed above it landed behind
        // the navigation bar with its Add / Edit rows unreachable.
        .popover(isPresented: $bookmarkChooserPresented, arrowEdge: .top) {
            bookmarkChooser
        }
        .offset(y: appeared ? 0 : -18)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(MASpring.default.animation) { appeared = true }
            refreshUndoState()
        }
        .onChange(of: visiblePage) { _, _ in
            // A page turn hands the controller its new canvas during this same
            // update; read once now and once after the transaction settles, so
            // the rail can never show the page that just left.
            refreshUndoState()
            DispatchQueue.main.async { refreshUndoState() }
        }
        // Every event that can flip undo/redo: a stroke closing its undo group,
        // an undo, a redo, and any ink settling on a page. This replaces a
        // 0.5 s poll, which woke the run loop twice a second for as long as the
        // marking screen was open.
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { _ in
            refreshUndoState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { _ in
            refreshUndoState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in
            refreshUndoState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageInkChanged)) { _ in
            refreshUndoState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .markingCanvasChanged)) { _ in
            refreshUndoState()
        }
    }

    /// Enough for every panel on one line.
    private static let oneRowWidth: CGFloat = 780
    /// Enough for inks + highlights and navigation stacked two rows deep.
    private static let twoRowWidth: CGFloat = 340

    private var rail: some View {
        HStack(spacing: 8) {
            panel {
                scrollCell
                ForEach(MarkingTool.allCases) { tool in
                    toolCell(tool)
                }
            }

            if bookmarksEnabled {
                panel {
                    bookmarkCell
                    if controller.isBookmarkToolActive {
                        bookmarkSubmodeCell(.add)
                        bookmarkSubmodeCell(.edit)
                    }
                }
            }

            if showsNavigation {
                if pageCount > 1 {
                    panel { pager }
                }
                panel { zoom }
            }

            panel {
                undoCell(symbol: "arrow.uturn.backward", title: "Undo", allowed: canUndo && inkActive) {
                    controller.undo()
                }
                undoCell(symbol: "arrow.uturn.forward", title: "Redo", allowed: canRedo && inkActive) {
                    controller.redo()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    /// The narrow-width fallback: inks on one row, navigation on the next.
    private var stackedRail: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                panel {
                    scrollCell
                    ForEach(MarkingTool.allCases) { tool in
                        toolCell(tool)
                    }
                }

                if bookmarksEnabled {
                    panel {
                        bookmarkCell
                        if controller.isBookmarkToolActive {
                            bookmarkSubmodeCell(.add)
                            bookmarkSubmodeCell(.edit)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                if showsNavigation {
                    if pageCount > 1 {
                        panel { pager }
                    }
                    panel { zoom }
                }

                panel {
                    undoCell(symbol: "arrow.uturn.backward", title: "Undo", allowed: canUndo && inkActive) {
                        controller.undo()
                    }
                    undoCell(symbol: "arrow.uturn.forward", title: "Redo", allowed: canRedo && inkActive) {
                        controller.redo()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    // MARK: Panels

    /// One rounded panel of related controls, the way the reference toolbar
    /// groups ink tools apart from navigation.
    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(MAColor.paperEdge, lineWidth: 1)
        }
        .shadow(color: MAShadow.tint.opacity(0.05), radius: 6, x: 0, y: 2)
    }

    /// The shared cell: icon over a short label, with the selected state
    /// carried by a tinted rounded background.
    private func cell<Icon: View>(
        title: String,
        selected: Bool,
        tint: Color,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            MAHaptic.fire(.light)
            action()
        } label: {
            VStack(spacing: 2) {
                icon()
                    .frame(height: 24)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? selectionForeground(tint) : MAColor.onSurfaceVariant)
            .frame(width: cell + 4, height: cell)
            .background(
                selected ? tint : Color.clear,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.pressable)
    }

    /// Label colour on the selected cell. A navy selection with navy text was
    /// there but unreadable; pale washes keep the ink colour instead.
    private func selectionForeground(_ tint: Color) -> Color {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        guard UIColor(tint).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return MAColor.onSurface
        }
        // Composite the tint over the light panel it sits on.
        let r = red * alpha + (1 - alpha)
        let g = green * alpha + (1 - alpha)
        let b = blue * alpha + (1 - alpha)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance < 0.62 ? MAColor.onPrimary : MAColor.onSurface
    }

    // MARK: Everyday tools

    /// Pan mode: ink input off so the page scrolls under the finger.
    private var scrollCell: some View {
        let selected = controller.isPanMode
        return cell(
            title: "Scroll",
            selected: selected,
            tint: MAColor.primary,
            action: {
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    controller.setPanMode(!controller.isPanMode)
                }
            }
        ) {
            Image(systemName: selected ? "hand.draw.fill" : "hand.draw")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(selected ? MAColor.onPrimary : MAColor.onSurfaceVariant)
        }
        .accessibilityLabel(selected ? "Scroll mode, selected" : "Scroll mode")
        .accessibilityIdentifier("panModeToggle")
    }

    private func toolCell(_ tool: MarkingTool) -> some View {
        let selected = controller.selectedTool == tool && inkActive
        return cell(
            title: tool.shortTitle,
            selected: selected,
            tint: tool == .eraser ? MAColor.inkWash : tool.swatch.opacity(0.18),
            action: {
                // Tapping the tool already in hand opens its colour and nib,
                // the way a note app does. The eraser has nothing to edit, so
                // a second tap on it hands the page back to scrolling.
                if controller.selectedTool == tool && inkActive {
                    if tool == .eraser {
                        withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                            controller.setPanMode(true)
                        }
                    } else {
                        styleTool = tool
                    }
                    return
                }
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    controller.apply(tool)
                }
            }
        ) {
            if tool == .eraser {
                Image(systemName: "eraser")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? MAColor.primary : MAColor.onSurfaceVariant)
            } else {
                // A pen tip in the ink's own colour beats a bare dot: it says
                // "this draws" as well as "this colour".
                Image(systemName: tool == .highlighter ? "highlighter" : "pencil.tip")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tool == .highlighter
                        ? tool.iconTint
                        : Color(uiColor: controller.style(for: tool).color))
            }
        }
        .accessibilityLabel(selected ? "\(tool.title), selected, tap again for colour and thickness" : tool.title)
        .accessibilityValue(
            tool == .eraser
                ? ""
                : "\(Int(controller.style(for: tool).width)) point nib"
        )
        .accessibilityIdentifier("tool-\(tool.rawValue)")
    }

    /// Colour and nib for the pen in hand: three nibs, six inks — the two
    /// choices a teacher actually makes mid-mark.
    private func toolOptions(_ tool: MarkingTool) -> some View {
        let style = controller.style(for: tool)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tool.title)
                    .font(.maLabelMD)
                    .foregroundStyle(MAColor.onSurface)
                Spacer(minLength: 8)
                Text("Colour & nib")
                    .font(.maCaption)
                    .foregroundStyle(MAColor.outline)
            }

            HStack(spacing: 14) {
                ForEach(style.widths, id: \.self) { width in
                    let isSelected = abs(style.width - width) < 0.01
                    Button {
                        MAHaptic.fire(.light)
                        var next = style
                        next.width = width
                        controller.setStyle(next, for: tool)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(isSelected ? MAColor.secondaryContainer : MAColor.surfaceContainer)
                            Circle()
                                .fill(Color(uiColor: style.color))
                                .frame(width: nibDiameter(width), height: nibDiameter(width))
                        }
                        .frame(width: 48, height: 48)
                        .overlay {
                            if isSelected {
                                Circle().strokeBorder(MAColor.primary, lineWidth: 2)
                            }
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(Int(width)) point nib")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityIdentifier("nib-\(Int(width))")
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                ForEach(Array(tool.palette.enumerated()), id: \.offset) { index, colour in
                    let isSelected = style.color.isEqual(colour)
                    Button {
                        MAHaptic.fire(.light)
                        var next = style
                        next.color = colour
                        controller.setStyle(next, for: tool)
                    } label: {
                        Circle()
                            .fill(Color(uiColor: colour))
                            .frame(width: 30, height: 30)
                            .overlay {
                                Circle().strokeBorder(MAColor.hairline, lineWidth: 1)
                            }
                            .overlay {
                                if isSelected {
                                    Circle().strokeBorder(MAColor.primary, lineWidth: 2.5)
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ink \(index + 1)")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityIdentifier("ink-\(index)")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(18)
        .frame(width: 372)
        .accessibilityIdentifier("penOptions")
        .presentationCompactAdaptation(.popover)
    }

    /// A nib's dot, scaled so thin/medium/thick read at a glance.
    private func nibDiameter(_ width: CGFloat) -> CGFloat {
        abs(width) < 10 ? 6 + width * 2.2 : 12 + width * 0.6
    }

    private var bookmarkCell: some View {
        let selected = controller.isBookmarkToolActive
        return cell(
            title: "Highlight",
            selected: selected,
            tint: MABookmark.ink,
            action: {
                if selected {
                    // Leaving highlight mode returns to scrolling;
                    // otherwise the pen would take over the next touch.
                    withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                        controller.setBookmarkMode(false)
                        controller.setPanMode(true)
                    }
                } else {
                    // One glyph, two jobs: ask which one before taking the
                    // page's touches away from scrolling.
                    bookmarkChooserPresented = true
                }
            }
        ) {
            Image(systemName: selected ? "bookmark.fill" : "bookmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(selected ? selectionForeground(MABookmark.ink) : MAColor.onSurfaceVariant)
        }
        .accessibilityLabel(selected ? "Bookmark tool, selected" : "Bookmark tool")
        .accessibilityIdentifier("bookmarkTool")
    }

    /// The two jobs the highlight tool does. Nothing on the page can be
    /// dragged outside `edit`, so this is also the only way to get there.
    private var bookmarkChooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Highlights")
                .font(.maLabelSM)
                .foregroundStyle(MAColor.onSurfaceVariant)
            chooserRow(
                .add,
                title: "Add highlight",
                detail: "Drag out a new section to come back to."
            )
            chooserRow(
                .edit,
                title: "Edit highlights",
                detail: "Move, resize or delete the ones on this page."
            )
        }
        .padding(16)
        .frame(width: 286)
        .presentationCompactAdaptation(.popover)
    }

    private func chooserRow(
        _ mode: BookmarkSubmode,
        title: String,
        detail: String
    ) -> some View {
        Button {
            bookmarkChooserPresented = false
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                controller.setBookmarkMode(true, submode: mode)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(MABookmark.ink)
                    .frame(width: 36, height: 36)
                    .background(
                        MABookmark.fill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onSurface)
                    Text(detail)
                        .font(.maCaption)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookmarkMode-\(mode.rawValue)")
    }

    /// Compact switch shown while the highlight tool is in hand, so the
    /// teacher can flip between drawing and rearranging without reopening
    /// the chooser.
    private func bookmarkSubmodeCell(_ mode: BookmarkSubmode) -> some View {
        let selected = controller.bookmarkSubmode == mode
        return Button {
            MAHaptic.fire(.light)
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                controller.setBookmarkSubmode(mode)
            }
        } label: {
            Image(systemName: mode.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? MAColor.primary : MAColor.onSurfaceVariant)
                .frame(width: 34, height: 40)
                .background(
                    selected ? MAColor.secondaryContainer : Color.clear,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(selected ? "\(mode.title) highlights, selected" : "\(mode.title) highlights")
        .accessibilityIdentifier("bookmarkSubmode-\(mode.rawValue)")
    }

    // MARK: Pager + zoom

    private var pager: some View {
        HStack(spacing: 2) {
            stepperIcon(symbol: "chevron.left", label: "Previous Page", identifier: "PagePrev") {
                onGotoPage(visiblePage - 1)
            }
            .disabled(visiblePage <= 0)
            .opacity(visiblePage > 0 ? 1 : 0.35)

            VStack(spacing: 1) {
                Text("Page")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(MAColor.outline)
                Text("\(visiblePage + 1) of \(pageCount)")
                    .font(.maLabelSM.monospacedDigit())
                    .foregroundStyle(MAColor.onSurface)
            }
            .frame(minWidth: 54)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Page \(visiblePage + 1) of \(pageCount)")
            .accessibilityIdentifier("pageChip")

            stepperIcon(symbol: "chevron.right", label: "Next Page", identifier: "PageNext") {
                onGotoPage(visiblePage + 1)
            }
            .disabled(visiblePage >= pageCount - 1)
            .opacity(visiblePage < pageCount - 1 ? 1 : 0.35)
        }
    }

    private var zoom: some View {
        HStack(spacing: 2) {
            stepperIcon(symbol: "minus.magnifyingglass", label: "Zoom Out", identifier: "ZoomOut") {
                if let onZoomOut { onZoomOut() } else { controller.pageCommands?.zoomOut() }
            }
            Text("\(zoomPercent)%")
                .font(.maLabelSM.monospacedDigit())
                .foregroundStyle(MAColor.onSurface)
                .frame(minWidth: 40)
                .accessibilityLabel("Zoom \(zoomPercent) percent")
                .accessibilityIdentifier("zoomLabel")
            stepperIcon(symbol: "plus.magnifyingglass", label: "Zoom In", identifier: "ZoomIn") {
                if let onZoomIn { onZoomIn() } else { controller.pageCommands?.zoomIn() }
            }
        }
    }

    private func stepperIcon(symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            MAHaptic.fire(.light)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 36, height: 36)
                .background(MAColor.surfaceContainer, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Undo

    /// Reads undo availability from the canvas the buttons act on, and writes
    /// it only when it changed — every write re-renders the rail.
    private func refreshUndoState() {
        let manager = controller.canvas?.undoManager
        let undo = manager?.canUndo ?? false
        let redo = manager?.canRedo ?? false
        if canUndo != undo { canUndo = undo }
        if canRedo != redo { canRedo = redo }
    }

    private func undoCell(symbol: String, title: String, allowed: Bool, action: @escaping () -> Void) -> some View {
        cell(
            title: title,
            selected: false,
            tint: .clear,
            action: action
        ) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(allowed ? MAColor.onSurface : MAColor.onSurfaceVariant.opacity(0.3))
        }
        .disabled(!allowed)
        .accessibilityLabel(title)
    }
}

extension MarkingTool {
    /// Caption under the tool cell — short enough for a 50-point column.
    var shortTitle: String {
        switch self {
        case .redPen: "Red"
        case .bluePen: "Blue"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        }
    }

    /// The glyph's colour. The highlighter's own ink is too pale to read as an
    /// icon, so it is darkened to amber; the blue pen likewise deepens.
    var iconTint: Color {
        switch self {
        case .redPen: MAInk.pen
        case .bluePen: Color(hex: "2A5AA8")
        case .highlighter: Color(hex: "C08A00")
        case .eraser: MAColor.onSurfaceVariant
        }
    }
}

import PencilKit
import SwiftUI

/// Goodnotes-style floating tool rail: ink tools, page pager and zoom stepper
/// (Goodnotes keeps navigation in the same bar), then undo/redo. A light
/// glass capsule that floats over the paper — content scrolls beneath it.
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

    @State private var canUndo = false
    @State private var canRedo = false
    /// The rail rises in from the bottom when the workspace opens.
    @State private var appeared = false

    private let undoCheck = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    /// Ink input is live only when neither scroll nor bookmark mode holds it.
    private var inkActive: Bool {
        !controller.isPanMode && !controller.isBookmarkToolActive
    }

    var body: some View {
        HStack(spacing: 4) {
            // Pan mode: ink input off so the page scrolls under the finger.
            Button {
                MAHaptic.fire(.light)
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    controller.setPanMode(!controller.isPanMode)
                }
            } label: {
                Image(systemName: controller.isPanMode ? "hand.draw.fill" : "hand.draw")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(controller.isPanMode ? MAColor.onPrimary : MAColor.onSurfaceVariant)
                    .frame(width: 36, height: 36)
                    .background(
                        controller.isPanMode ? MAColor.primary : .clear,
                        in: Circle()
                    )
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(controller.isPanMode ? "Scroll mode, selected" : "Scroll mode")
            .accessibilityIdentifier("panModeToggle")

            ForEach(MarkingTool.allCases) { tool in
                toolButton(tool)
            }

            if bookmarksEnabled {
                bookmarkButton
            }

            if showsNavigation {
                Divider()
                    .frame(height: 22)
                    .padding(.horizontal, 2)

                if pageCount > 1 {
                    pagerChip
                    Divider()
                        .frame(height: 22)
                        .padding(.horizontal, 2)
                }

                zoomChip

                Divider()
                    .frame(height: 22)
                    .padding(.horizontal, 2)
            }

            undoButton(symbol: "arrow.uturn.backward", label: "Undo", allowed: canUndo && inkActive) {
                controller.undo()
            }
            undoButton(symbol: "arrow.uturn.forward", label: "Redo", allowed: canRedo && inkActive) {
                controller.redo()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.paperEdge, lineWidth: 1)
        }
        .maElevation(.floating)
        .offset(y: appeared ? 0 : 18)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(MASpring.default.animation) { appeared = true }
        }
        .onReceive(undoCheck) { _ in
            guard let manager = controller.canvas?.undoManager else { return }
            canUndo = manager.canUndo
            canRedo = manager.canRedo
        }
    }

    // MARK: Pager + zoom

    @ViewBuilder
    private var pagerChip: some View {
        HStack(spacing: 2) {
            stepperIcon(symbol: "chevron.left", label: "Previous Page", identifier: "PagePrev") {
                onGotoPage(visiblePage - 1)
            }
            .disabled(visiblePage <= 0)
            .opacity(visiblePage > 0 ? 1 : 0.35)

            Text("Page \(visiblePage + 1) of \(pageCount)")
                .font(.maLabelSM.monospacedDigit())
                .padding(.horizontal, 4)
                .accessibilityLabel("Page \(visiblePage + 1) of \(pageCount)")
                .accessibilityIdentifier("pageChip")

            stepperIcon(symbol: "chevron.right", label: "Next Page", identifier: "PageNext") {
                onGotoPage(visiblePage + 1)
            }
            .disabled(visiblePage >= pageCount - 1)
            .opacity(visiblePage < pageCount - 1 ? 1 : 0.35)
        }
    }

    private var zoomChip: some View {
        HStack(spacing: 2) {
            stepperIcon(symbol: "minus.magnifyingglass", label: "Zoom Out", identifier: "ZoomOut") {
                if let onZoomOut { onZoomOut() } else { controller.pageCommands?.zoomOut() }
            }
            Text("\(zoomPercent)%")
                .font(.maLabelSM.monospacedDigit())
                .frame(minWidth: 36)
                .accessibilityLabel("Zoom \(zoomPercent) percent")
                .accessibilityIdentifier("zoomLabel")
            stepperIcon(symbol: "plus.magnifyingglass", label: "Zoom In", identifier: "ZoomIn") {
                if let onZoomIn { onZoomIn() } else { controller.pageCommands?.zoomIn() }
            }
        }
    }

    private func stepperIcon(symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 28, height: 28)
                .background(MAColor.surfaceContainer, in: Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Tools

    private func toolButton(_ tool: MarkingTool) -> some View {
        Button {
            // Tapping the tool that is already in hand hands the surface back
            // to scrolling. It is the quickest way out of ink mode without
            // hunting for the hand toggle — and it means a teacher can never
            // get stuck in a tool they no longer want.
            if controller.selectedTool == tool && inkActive {
                MAHaptic.fire(.light)
                withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                    controller.setPanMode(true)
                }
                return
            }
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                controller.apply(tool)
            }
        } label: {
            if tool == .eraser {
                // A solid eraser icon rather than an ambiguous grey dot.
                Image(systemName: "eraser")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(
                        controller.selectedTool == tool && inkActive
                            ? MAColor.onPrimary
                            : MAColor.onSurfaceVariant
                    )
                    .frame(width: 36, height: 36)
                    .background(
                        controller.selectedTool == tool && inkActive
                            ? MAColor.primary
                            : MAColor.surfaceContainer,
                        in: Circle()
                    )
            } else {
                Circle()
                    .fill(tool.swatch)
                    .frame(width: 16, height: 16)
                    .modifier(SelectedToolBackground(tool: tool, controller: controller))
            }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(controller.selectedTool == tool && inkActive ? "\(tool.title), selected" : tool.title)
        .accessibilityIdentifier("tool-\(tool.rawValue)")
    }

    // MARK: Bookmark tool

    private var bookmarkButton: some View {
        Button {
            MAHaptic.fire(.light)
            withAnimation(MASpring.resolved(.snap, reduceMotion: false)) {
                if controller.isBookmarkToolActive {
                    // Leaving highlight mode returns to scrolling; otherwise
                    // the pen would take over the very next touch.
                    controller.setBookmarkMode(false)
                    controller.setPanMode(true)
                } else {
                    controller.setBookmarkMode(true)
                }
            }
        } label: {
            Image(systemName: controller.isBookmarkToolActive ? "bookmark.fill" : "bookmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(controller.isBookmarkToolActive ? MAColor.onPrimary : MAColor.onSurfaceVariant)
                .frame(width: 36, height: 36)
                .background(
                    controller.isBookmarkToolActive ? MABookmark.ink : .clear,
                    in: Circle()
                )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(controller.isBookmarkToolActive ? "Bookmark tool, selected" : "Bookmark tool")
        .accessibilityIdentifier("bookmarkTool")
    }

    private func undoButton(symbol: String, label: String, allowed: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(allowed ? MAColor.onSurface : MAColor.onSurfaceVariant.opacity(0.35))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.pressable)
        .disabled(!allowed)
        .accessibilityLabel(label)
    }
}

/// Selected tools sit on DESIGN.md's ink-tinted ghost pill
/// (`rgba(44,64,117,0.08)`); dimmed while pan or bookmark mode holds the
/// input. Icons only — the accessibility labels carry the names.
private struct SelectedToolBackground: ViewModifier {
    let tool: MarkingTool
    @ObservedObject var controller: CanvasToolController

    private var isSelected: Bool {
        controller.selectedTool == tool && !controller.isPanMode && !controller.isBookmarkToolActive
    }

    private var dimmed: Bool {
        controller.isPanMode || controller.isBookmarkToolActive
    }

    func body(content: Content) -> some View {
        if tool == .eraser {
            content
                .background(isSelected ? MAColor.inkWash : .clear, in: Circle())
                .opacity(dimmed ? 0.45 : 1)
        } else {
            content
                .padding(5)
                .background(isSelected ? MAColor.inkWash : .clear, in: Circle())
                .opacity(dimmed ? 0.45 : 1)
        }
    }
}

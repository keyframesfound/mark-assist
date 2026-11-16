import PencilKit
import SwiftUI
import UIKit

/// Commands the chrome (page pager, zoom buttons, bookmark list) can drive
/// the paper scroller with.
@MainActor
protocol PageCommands: AnyObject {
    func zoomIn()
    func zoomOut()
    func scrollToPage(_ index: Int)
    func scrollToBookmark(_ bookmark: BookmarkRect)
}

/// GoodNotes-style page navigator. One real `UIScrollView` owns the whole
/// continuous page stack: pinch zooms, dragging pans (natively, with
/// momentum) whether zoomed or not, and the PencilKit canvases ride inside
/// the zoomed content. Replaces the old SwiftUI `scaleEffect` zoom whose
/// competing drag gestures left zoomed pages unable to scroll.
struct PageZoomScroller: UIViewControllerRepresentable {
    let pages: [SubmissionPage]
    let controller: CanvasToolController
    let allResults: [QuestionResult]
    let allBookmarks: [BookmarkRect]
    var bookmarkEpoch: Int = 0
    let onStateChange: () -> Void
    let onCreateBookmark: (Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }
    let onVisiblePage: (Int) -> Void
    let onZoomChange: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> PageScrollContainerVC {
        let vc = PageScrollContainerVC()
        vc.coordinator = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PageScrollContainerVC, context: Context) {
        context.coordinator.hook(vc)
        let sorted = pages.sorted { $0.pageIndex < $1.pageIndex }
        vc.setContent(
            PageStackView(
                pages: pages,
                controller: controller,
                bookmarkMode: controller.isBookmarkToolActive,
                allResults: allResults,
                allBookmarks: allBookmarks,
                bookmarkEpoch: bookmarkEpoch,
                onStateChange: onStateChange,
                onCreateBookmark: onCreateBookmark,
                onDeleteBookmark: onDeleteBookmark,
                onEditNoteBookmark: onEditNoteBookmark
            ),
            pageSizes: sorted.map { CGSize(width: $0.width, height: $0.height) },
            pageIndexes: sorted.map(\.pageIndex)
        )
    }

    final class Coordinator {
        var parent: PageZoomScroller
        init(parent: PageZoomScroller) { self.parent = parent }

        func hook(_ vc: PageScrollContainerVC) {
            vc.coordinator = self
        }
    }
}

/// The SwiftUI content hosted inside the zooming scroll view. Observes the
/// tool controller so pen and scroll-mode switches re-render the canvases
/// through SwiftUI's own diffing, without re-hosting the rootView.
struct PageStackView: View {
    let pages: [SubmissionPage]
    @ObservedObject var controller: CanvasToolController
    let bookmarkMode: Bool
    let allResults: [QuestionResult]
    let allBookmarks: [BookmarkRect]
    var bookmarkEpoch: Int = 0
    let onStateChange: () -> Void
    let onCreateBookmark: (Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 18) {
            ForEach(pages.sorted { $0.pageIndex < $1.pageIndex }) { page in
                PageCompositeView(
                    page: page,
                    controller: controller,
                    bookmarkMode: bookmarkMode,
                    allResults: allResults,
                    allBookmarks: allBookmarks,
                    onStateChange: onStateChange,
                    onCreateBookmark: onCreateBookmark,
                    onDeleteBookmark: onDeleteBookmark,
                    onEditNoteBookmark: onEditNoteBookmark
                )
                .padding(.horizontal, 24)
            }
        }
        .padding(.vertical, 24)
    }
}

/// UIKit container: a scroll view whose zoomable content is the hosted page
/// stack. Owns zoom bounds, content centering, double-tap zoom and the
/// pencil/finger touch split, plus the page indicator math.
final class PageScrollContainerVC: UIViewController {
    weak var coordinator: PageZoomScroller.Coordinator?
    weak var commandTarget: CanvasToolController?

    private(set) var scrollView: UIScrollView!
    private var hosting: UIHostingController<PageStackView>?
    private var pageSizes: [CGSize] = []
    private var pageIndexes: [Int] = []
    private var baseContentSize: CGSize = .zero
    private var lastContentSignature = ""
    private var lastReportedPage = -1
    private var lastReportedZoom = -1
    /// The hosted stack is invisible until its first correct layout, so the
    /// paper never flashes at the wrong size/offset while opening.
    private var hasRevealedContent = false

    override func loadView() {
        scrollView = UIScrollView()
        // Warm paper canvas behind the white pages (MAColor.surfaceLow).
        scrollView.backgroundColor = UIColor(red: 0.957, green: 0.953, blue: 0.945, alpha: 1)
        scrollView.alwaysBounceVertical = true
        // The page overlays (bookmark capture layer, ink gestures) need
        // touches immediately — the default touch delay eats short drags.
        scrollView.delaysContentTouches = false
        scrollView.bouncesZoom = true
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.delegate = self

        // Pencil must draw; fingers must navigate. PencilKit's own gesture
        // machinery handles the pencil/finger split against an enclosing
        // scroll view — the scroll view's built-in recognizers forbid
        // external delegates, so no touch filtering is installed here.
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        scrollView.addGestureRecognizer(doubleTap)

        view = scrollView
    }

    func setContent(_ content: PageStackView, pageSizes: [CGSize], pageIndexes: [Int]) {
        self.pageSizes = pageSizes
        self.pageIndexes = pageIndexes
        content.controller.pageCommands = self
        // Only re-host when the content actually changed — zoom ticks and
        // page chips re-render SwiftUI constantly, and a full rootView swap
        // on each would hitch the pinch.
        let signature = contentSignature(content)
        if signature != lastContentSignature {
            lastContentSignature = signature
            if let hosting {
                hosting.rootView = content
                hosting.view.invalidateIntrinsicContentSize()
            } else {
                let hosting = UIHostingController(rootView: content)
                hosting.sizingOptions = [.intrinsicContentSize]
                hosting.view.backgroundColor = .clear
                hosting.view.alpha = 0
                addChild(hosting)
                scrollView.addSubview(hosting.view)
                hosting.didMove(toParent: self)
                self.hosting = hosting
            }
        }
        view.setNeedsLayout()
        // SwiftUI sizes this view on its own schedule; retry after the
        // current transaction so the content always gets a real width.
        DispatchQueue.main.async { [weak self] in
            self?.relayoutContent()
        }
        applyInputMode()
    }

    private func contentSignature(_ content: PageStackView) -> String {
        let pageIDs = content.pages.map(\.id.uuidString).joined(separator: ",")
        let resultIDs = content.allResults.map(\.id.uuidString).joined(separator: ",")
        let bookmarkIDs = content.allBookmarks.map(\.id.uuidString).joined(separator: ",")
        let controllerID = ObjectIdentifier(content.controller).hashValue
        // Bookmark mode inserts/removes the capture layer over the pages —
        // a structural swap the hosted tree cannot observe on its own.
        return "\(pageIDs)|\(resultIDs)|\(bookmarkIDs)|\(controllerID)|\(content.bookmarkMode)|\(content.bookmarkEpoch)"
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        relayoutContent()
    }

    /// Size the hosted stack to the viewport width (fit-width, like
    /// GoodNotes), preserving the current zoom through relayouts.
    private func relayoutContent() {
        guard let hosting else { return }
        let width = scrollView.bounds.width
        guard width > 10 else { return }
        let fit = hosting.view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // A hosting view can report garbage before its first SwiftUI layout
        // pass — never let that collapse the content to nothing.
        guard fit.width > 10, fit.height > 10 else {
            NSLog("ZOOM-LAYOUT skipped width=%.0f fit=%.0fx%.0f", width, fit.width, fit.height)
            return
        }
        let zoom = scrollView.zoomScale
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        hosting.view.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        baseContentSize = fit
        centerContent()
        reportState()

        // Reveal only after the frame, content size and centering insets are
        // all in place — otherwise the page pops in off-centre for a frame.
        if !hasRevealedContent {
            hasRevealedContent = true
            hosting.view.alpha = 1
        }
    }

    /// Keep the zoomed content centered over any empty space.
    private func centerContent() {
        guard let content = hosting?.view else { return }
        let insetH = Swift.max((scrollView.bounds.width - content.frame.width) / 2, 0)
        let insetV = Swift.max((scrollView.bounds.height - content.frame.height) / 2, 0)
        scrollView.contentInset = UIEdgeInsets(top: insetV, left: insetH, bottom: insetV, right: insetH)
    }

    /// Scroll mode hands navigation to the scroll view; ink mode hands the
    /// finger to the canvas on environments where the mouse/finger draws.
    /// On real hardware the canvas stays pencil-only, so fingers scroll even
    /// while the pen tool is selected — GoodNotes behaviour.
    private func applyInputMode() {
        let controller = coordinator?.parent.controller
        let bookmarkActive = controller?.isBookmarkToolActive ?? false
        // Bookmark mode hands every drag to the page's capture layer, so the
        // scroll view's pan must stand down. Ink mode (anyInput environments)
        // hands the finger to the canvas; pencil-only hardware keeps fingers
        // scrolling even with a pen selected.
        let panOwnsTouch = !bookmarkActive
            && ((controller?.isPanMode ?? true) || !CanvasInputEnvironment.anyInputAllowed)
        scrollView.panGestureRecognizer.isEnabled = panOwnsTouch
        NSLog("BM-INPUT pan=%d bookmark=%d", panOwnsTouch ? 1 : 0, bookmarkActive ? 1 : 0)
    }

    private func reportState() {
        let zoom = Int((scrollView.zoomScale * 100).rounded())
        if zoom != lastReportedZoom {
            lastReportedZoom = zoom
            coordinator?.parent.onZoomChange(zoom)
        }
        let page = currentPagePosition()
        if page != lastReportedPage {
            lastReportedPage = page
            coordinator?.parent.onVisiblePage(page)
        }
    }

    /// Top offset (in unzoomed content coordinates) of every page, derived
    /// from the stack's deterministic layout (24pt edges, 18pt gaps,
    /// aspect-fit pages).
    private func pageTopOffsets() -> [CGFloat] {
        let drawWidth = baseContentSize.width - 48
        guard pageSizes.count == pageIndexes.count, drawWidth > 10 else { return [] }
        var tops: [CGFloat] = []
        var y: CGFloat = 24
        for size in pageSizes {
            tops.append(y)
            y += drawWidth * size.height / Swift.max(size.width, 1) + 18
        }
        return tops
    }

    /// Which page (position in the sorted stack) sits under the viewport's
    /// centre.
    private func currentPagePosition() -> Int {
        let tops = pageTopOffsets()
        guard !tops.isEmpty else { return 0 }
        let visibleCenter = (scrollView.contentOffset.y + scrollView.adjustedContentInset.top + scrollView.bounds.height * 0.5)
            / Swift.max(scrollView.zoomScale, 0.01)
        var index = 0
        for (i, top) in tops.enumerated() where top <= visibleCenter {
            index = i
        }
        return min(index, tops.count - 1)
    }

    // MARK: Commands (scores panel, pager, zoom buttons)

    private func scrollToBaseY(_ baseY: CGFloat) {
        let target = baseY * scrollView.zoomScale - scrollView.bounds.height * 0.4
        let maxY = Swift.max(
            scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height,
            -scrollView.adjustedContentInset.top
        )
        let clamped = Swift.min(Swift.max(target, -scrollView.adjustedContentInset.top), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clamped), animated: true)
    }

    private func zoomBy(factor: CGFloat) {
        let current = scrollView.zoomScale
        let next = Swift.min(Swift.max(current * factor, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        guard abs(next - current) > 0.01 else { return }
        // Keep the viewport centre anchored on the same content point.
        let ratio = next / current
        let centerX = (scrollView.contentOffset.x + scrollView.bounds.midX) * ratio - scrollView.bounds.midX
        let centerY = (scrollView.contentOffset.y + scrollView.bounds.midY) * ratio - scrollView.bounds.midY
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            self.scrollView.zoomScale = next
            self.scrollView.contentOffset = CGPoint(x: centerX, y: centerY)
        }
    }

    // MARK: Double-tap zoom

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: scrollView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            let origin = CGPoint(
                x: point.x + scrollView.contentOffset.x - size.width / 2,
                y: point.y + scrollView.contentOffset.y - size.height / 2
            )
            scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
        }
    }
}

extension PageScrollContainerVC: PageCommands {
    func zoomIn() {
        zoomBy(factor: 1.3)
    }

    func zoomOut() {
        zoomBy(factor: 1 / 1.3)
    }

    func scrollToPage(_ position: Int) {
        let tops = pageTopOffsets()
        guard tops.indices.contains(position) else { return }
        scrollToBaseY(tops[position] + 1)
    }

    func scrollToBookmark(_ bookmark: BookmarkRect) {
        guard let position = pageIndexes.firstIndex(where: { $0 == bookmark.pageIndex }) else { return }
        let tops = pageTopOffsets()
        guard tops.indices.contains(position) else { return }
        let drawWidth = baseContentSize.width - 48
        let size = pageSizes[position]
        let pageHeight = drawWidth * size.height / Swift.max(size.width, 1)
        scrollToBaseY(tops[position] + CGFloat(bookmark.originY + bookmark.height / 2) * pageHeight)
    }
}

extension PageScrollContainerVC: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        hosting?.view
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        reportState()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportState()
    }
}

extension PageScrollContainerVC: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // The double-tap must not fight the scroll's built-in recognizers.
        false
    }
}

/// Where input maps to ink.
enum CanvasInputEnvironment {
    /// The simulator and the Mac "Designed for iPad" runtime have no pencil:
    /// mouse input draws when the teacher picks a pen, and scroll mode
    /// navigates. Real hardware is pencil-only (finger scrolls, pencil draws)
    /// so navigation never needs a toggle there.
    static var anyInputAllowed: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        ProcessInfo.processInfo.arguments.contains("-allowAnyInput")
        #endif
    }
}

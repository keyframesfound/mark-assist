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
    /// Bring a specific question to the top of the viewport — the sidebar's
    /// mark rows jump to the answer, not just the page it lives on.
    func scrollToQuestion(pageIndex: Int, anchorY: Double)
}

/// GoodNotes-style page navigator. One real `UIScrollView` owns the whole
/// continuous page stack: pinch zooms, dragging pans (natively, with
/// momentum) whether zoomed or not, and the PencilKit canvases ride inside
/// the zoomed content. Replaces the old SwiftUI `scaleEffect` zoom whose
/// competing drag gestures left zoomed pages unable to scroll.
struct PageZoomScroller: UIViewControllerRepresentable {
    let pages: [ReviewPage]
    /// Observed so the scroll view can react to the current tool. Scrolling
    /// itself stays finger-only; the Pencil is filtered out at the recogniser.
    @ObservedObject var controller: CanvasToolController
    var bookmarkEpoch: Int = 0
    let onStateChange: (Submission) -> Void
    /// Fresh ink only — saved and re-exported on the paper's own slow clock.
    var onInkChanged: (Submission) -> Void = { _ in }
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onMoveBookmark: (BookmarkRect) -> Void = { _ in }
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }
    var onShowReasoning: (QuestionResult) -> Void = { _ in }
    /// The paper's display switches, passed in so a change re-hosts the page
    /// stack: the canvases live inside a hosted UIKit scroll view, where a
    /// model read alone does not redraw them.
    var showsComments: Bool = true
    var showsAnswerAreas: Bool = true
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
        vc.setContent(
            PageStackView(
                pages: pages,
                controller: controller,
                bookmarkMode: controller.isBookmarkToolActive,
                bookmarkEpoch: bookmarkEpoch,
                onStateChange: onStateChange,
                onInkChanged: onInkChanged,
                onCreateBookmark: onCreateBookmark,
                onDeleteBookmark: onDeleteBookmark,
                onMoveBookmark: onMoveBookmark,
                onEditNoteBookmark: onEditNoteBookmark,
                onShowReasoning: onShowReasoning,
                showsComments: showsComments,
                showsAnswerAreas: showsAnswerAreas
            ),
            pageSizes: pages.map { CGSize(width: $0.page.width, height: $0.page.height) },
            pageIndexes: pages.map { $0.page.pageIndex }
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
    let pages: [ReviewPage]
    @ObservedObject var controller: CanvasToolController
    let bookmarkMode: Bool
    var bookmarkEpoch: Int = 0
    let onStateChange: (Submission) -> Void
    var onInkChanged: (Submission) -> Void = { _ in }
    let onCreateBookmark: (Submission, Int, CGRect) -> Void
    let onDeleteBookmark: (BookmarkRect) -> Void
    var onMoveBookmark: (BookmarkRect) -> Void = { _ in }
    var onEditNoteBookmark: (BookmarkRect) -> Void = { _ in }
    var onShowReasoning: (QuestionResult) -> Void = { _ in }
    /// Display switches, passed down rather than read from the model: the
    /// canvases live inside a hosted UIKit scroll view, where a model read
    /// alone does not redraw them.
    var showsComments: Bool = true
    var showsAnswerAreas: Bool = true

    var body: some View {
        VStack(spacing: 18) {
            ForEach(pages) { review in
                PageCompositeView(
                    page: review.page,
                    controller: controller,
                    bookmarkMode: bookmarkMode,
                    pageResults: review.results,
                    pageBookmarks: review.bookmarks,
                    flashMarkID: review.flashMarkID,
                    flashToken: review.flashToken,
                    onStateChange: onStateChange,
                    onInkChanged: onInkChanged,
                    onShowReasoning: onShowReasoning,
                    showsComments: showsComments,
                    showsAnswerAreas: showsAnswerAreas,
                    onCreateBookmark: onCreateBookmark,
                    onDeleteBookmark: onDeleteBookmark,
                    onMoveBookmark: onMoveBookmark,
                    onEditNoteBookmark: onEditNoteBookmark
                )
                .overlay(alignment: .topLeading) {
                    if let label = review.studentLabel {
                        Text(label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MAColor.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            // A solid fill, not `.ultraThinMaterial`: a backdrop
                            // blur inside a zooming scroll view re-samples
                            // everything behind it on every zoom tick, and in
                            // question mode there is one of these per page.
                            // Over white paper the two are indistinguishable.
                            .background(MAColor.surface.opacity(0.92), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(MAColor.hairline, lineWidth: 0.5)
                            }
                            .padding(10)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.leading, 0)
                .padding(.trailing, 12)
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
    /// The viewport width the paper was last fitted to. A change means the
    /// column was resized, not that the teacher scrolled.
    private var lastLayoutWidth: CGFloat = 0
    private var lastContentSignature = ""
    /// The tree last handed in, kept so a width change can re-host it.
    private var lastContent: PageStackView?
    private var lastReportedPage = -1
    private var lastReportedZoom = -1
    /// The hosted stack is invisible until its first correct layout, so the
    /// paper never flashes at the wrong size/offset while opening. The
    /// workspace itself is a cover at its final width now, so the first
    /// layout is the only one — reveal on it.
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

        // A finger navigates; the Pencil only ever writes. Without this the pan
        // recogniser can begin on a Pencil stroke and the score box never sees it.
        let fingerOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.panGestureRecognizer.allowedTouchTypes = fingerOnly
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = fingerOnly

        // PencilKit still draws the pages' ink, but scroll and zoom here are
        // finger-only, so no pencil stroke can start a pan or a zoom.
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        doubleTap.allowedTouchTypes = fingerOnly
        scrollView.addGestureRecognizer(doubleTap)

        view = scrollView
    }

    func setContent(_ content: PageStackView, pageSizes: [CGSize], pageIndexes: [Int]) {
        lastContent = content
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

    /// Cheap structural fingerprint of the hosted stack. Hashes every id and
    /// label one by one — an integer fold, not five joined UUID strings — so
    /// it stays offline-free on the main thread. Every input the hosted tree
    /// can't observe on its own is folded in, so the re-host still fires when
    /// any of them change; a collision here would silently skip a re-host, so
    /// nothing is sampled — every page, result and bookmark id counts.
    private func contentSignature(_ content: PageStackView) -> String {
        var hasher = Hasher()
        for page in content.pages {
            hasher.combine(page.id)
            hasher.combine(page.studentLabel)
            hasher.combine(page.flashMarkID)
            hasher.combine(page.flashToken)
            for result in page.results { hasher.combine(result.id) }
            for bookmark in page.bookmarks { hasher.combine(bookmark.id) }
        }
        // Bookmark mode inserts/removes the capture layer over the pages —
        // a structural swap the hosted tree cannot observe on its own.
        hasher.combine(content.bookmarkMode)
        hasher.combine(content.bookmarkEpoch)
        // The display switches add/remove the mark-label and answer-area
        // overlays. That is also a structural re-host the hosted tree cannot
        // observe by itself, but it stays a re-host of this scroll view's
        // rootView rather than a view-identity change upstream — a new id
        // would rebuild the scroll view and drop the teacher back to the top.
        hasher.combine(content.showsComments)
        hasher.combine(content.showsAnswerAreas)
        let controllerID = ObjectIdentifier(content.controller).hashValue
        hasher.combine(controllerID)
        return "\(hasher.finalize())|\(controllerID)"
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

        // A narrower column — the reference drawer opening — re-fits every page
        // shorter, so the same content offset lands on a different part of the
        // paper and the section being read slides away. Capture the page under
        // the eye before the geometry changes, then put it back the same
        // distance down the viewport afterwards.
        let refit = lastLayoutWidth > 0 && abs(width - lastLayoutWidth) > 0.5
        let anchor = refit ? viewportAnchor() : nil
        lastLayoutWidth = width

        // The stack's height is deterministic from the page aspect ratios
        // (24pt vertical padding, 18pt gaps, pages fitted to width - 12), so it is
        // computed rather than measured. `sizeThatFits` lays the whole
        // SwiftUI tree out, and doing that on every divider-drag update made
        // the tear-off feel heavy; the final layout pass still happens when
        // the frame below changes.
        let fit = fitSize(forWidth: width)
            ?? hosting.view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // A hosting view can report garbage before its first SwiftUI layout
        // pass — never let that collapse the content to nothing.
        guard fit.width > 10, fit.height > 10 else {
            NSLog("ZOOM-LAYOUT skipped width=%.0f fit=%.0fx%.0f", width, fit.width, fit.height)
            return
        }
        let zoom = scrollView.zoomScale
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        hosting.view.frame = CGRect(origin: .zero, size: size)
        // A new width only reaches the SwiftUI content on its own schedule;
        // until it does, the hosted tree's gestures still belong to the old
        // layout, and taps on the paper land nowhere. Lay it out here, while
        // the frame and the content size already match.
        scrollView.contentSize = size
        baseContentSize = fit
        centerContent()
        place(anchor)
        reportState()

        // Reveal only after the frame, content size and centering insets are
        // all in place — and in the same layout pass, so the paper is already
        // on the page when the workspace appears.
        revealContentIfNeeded()
    }

    /// The page and the fraction into it that sit 40 % down the viewport — the
    /// same point `scrollToBaseY` aims at.
    private func viewportAnchor() -> (page: Int, fraction: CGFloat)? {
        let zoom = scrollView.zoomScale
        guard zoom > 0 else { return nil }
        let tops = pageTopOffsets()
        guard !tops.isEmpty else { return nil }
        let centre = (scrollView.contentOffset.y + scrollView.bounds.height * 0.4) / zoom
        var index = Swift.min(tops.count, pageSizes.count) - 1
        while index >= 0 {
            if centre >= tops[index] {
                let height = pageHeight(at: index)
                guard height > 1 else { break }
                let fraction = Swift.min(Swift.max((centre - tops[index]) / height, 0), 1)
                return (index, fraction)
            }
            index -= 1
        }
        return nil
    }

    /// Puts the anchor back where it was, in the new geometry. No animation:
    /// this happens inside a layout pass, and animating it was the cost that
    /// made opening the drawer feel heavy.
    private func place(_ anchor: (page: Int, fraction: CGFloat)?) {
        guard let anchor else { return }
        let tops = pageTopOffsets()
        guard tops.indices.contains(anchor.page) else { return }
        let baseY = tops[anchor.page] + anchor.fraction * pageHeight(at: anchor.page)
        let target = baseY * scrollView.zoomScale - scrollView.bounds.height * 0.4
        let maxY = Swift.max(
            scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height,
            -scrollView.adjustedContentInset.top
        )
        let clamped = Swift.min(Swift.max(target, -scrollView.adjustedContentInset.top), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clamped), animated: false)
    }

    /// One page's height at the current width, in unzoomed points.
    private func pageHeight(at index: Int) -> CGFloat {
        guard pageSizes.indices.contains(index) else { return 0 }
        let size = pageSizes[index]
        return (baseContentSize.width - 12) * size.height / Swift.max(size.width, 1)
    }

    /// Height of the page stack at a given width, from the page aspect ratios
    /// alone. Mirrors `PageStackView`'s layout exactly: 24pt vertical padding,
    /// 18pt between pages, each page fitted to the width minus 24pt a side.
    private func fitSize(forWidth width: CGFloat) -> CGSize? {
        guard !pageSizes.isEmpty else { return nil }
        let drawWidth = width - 12
        guard drawWidth > 10 else { return nil }
        var height: CGFloat = 48
        for (index, size) in pageSizes.enumerated() {
            height += drawWidth * size.height / Swift.max(size.width, 1)
            if index > 0 { height += 18 }
        }
        return CGSize(width: width, height: height.rounded(.up))
    }

    /// First paint only — the paper arrives composed with the workspace
    /// instead of popping in after an empty canvas.
    private func revealContentIfNeeded() {
        guard !hasRevealedContent, let hosting else { return }
        hasRevealedContent = true
        hosting.view.alpha = 1
    }

    /// Centre the content across, but pin it to the TOP.
    ///
    /// Centring vertically meant the paper slid down the screen whenever the
    /// column narrowed — opening the reference sidebar re-fitted the page
    /// shorter, and half of the reclaimed height was added above it. Pinned to
    /// the top, the same lines stay under the Pencil when the drawer opens.
    private func centerContent() {
        guard let content = hosting?.view else { return }
        let insetH = Swift.max((scrollView.bounds.width - content.frame.width) / 2, 0)
        let insetBottom = Swift.max(scrollView.bounds.height - content.frame.height, 0)
        scrollView.contentInset = UIEdgeInsets(top: 0, left: insetH, bottom: insetBottom, right: insetH)
    }

    private func applyInputMode() {
        // Scrolling and zooming are finger gestures; the Pencil is filtered out
        // at the recogniser level, so nothing here has to trade with ink or
        // highlights. Keep the pan live even while the highlight tool is on —
        // the feed and the page still need to be navigable with a finger.
        scrollView.panGestureRecognizer.isEnabled = true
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
        let drawWidth = baseContentSize.width - 12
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
        let drawWidth = baseContentSize.width - 12
        let size = pageSizes[position]
        let pageHeight = drawWidth * size.height / Swift.max(size.width, 1)
        scrollToBaseY(tops[position] + CGFloat(bookmark.originY + bookmark.height / 2) * pageHeight)
    }

    /// Jump so the question's mark lands in the upper-middle of the paper —
    /// high enough to lead the screen, low enough to keep its working visible
    /// below it. The sidebar list reads top-down, so this is where the eye
    /// expects the answer it just tapped.
    func scrollToQuestion(pageIndex: Int, anchorY: Double) {
        guard let position = pageIndexes.firstIndex(of: pageIndex) else {
            scrollToPage(pageIndex)
            return
        }
        let tops = pageTopOffsets()
        guard tops.indices.contains(position) else { return }
        let drawWidth = baseContentSize.width - 12
        let size = pageSizes[position]
        let pageHeight = drawWidth * size.height / Swift.max(size.width, 1)
        let baseY = tops[position] + CGFloat(anchorY) * pageHeight

        // Upper middle: about a third of the way down the viewport.
        let upperMiddle: CGFloat = 0.32
        let desired = baseY * scrollView.zoomScale - scrollView.bounds.height * upperMiddle
        let minY = -scrollView.adjustedContentInset.top
        let maxY = Swift.max(
            scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height,
            minY
        )
        let clamped = Swift.min(Swift.max(desired, minY), maxY)
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: clamped),
            animated: true
        )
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

/// Filter the Pencil out of an enclosing SwiftUI `ScrollView`'s pan.
///
/// SwiftUI gives no API for touch types, and a ScrollView reaches a
/// UIScrollView through the responder chain. Placed as a zero-size
/// background inside the scroll content, this finds that scroll view once it
/// is in a window and restricts scrolling to fingers, so a Pencil stroke
/// inside a feed card can never turn into a horizontal scroll.
struct PencilOnlyScrollLock: UIViewRepresentable {
    func makeUIView(context: Context) -> LockView { LockView() }
    func updateUIView(_ view: LockView, context: Context) {}

    final class LockView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scroll = enclosingScrollView() else { return }
            let fingerOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            scroll.panGestureRecognizer.allowedTouchTypes = fingerOnly
            scroll.pinchGestureRecognizer?.allowedTouchTypes = fingerOnly
        }
        private func enclosingScrollView() -> UIScrollView? {
            var node: UIView? = superview
            while let current = node {
                if let scroll = current as? UIScrollView { return scroll }
                node = current.superview
            }
            return nil
        }
    }
}

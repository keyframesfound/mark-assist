import SwiftUI
import UIKit

/// Transparent UIKit gesture surface for a bookmark rectangle.
///
/// Only the Apple Pencil moves a highlight. SwiftUI's `DragGesture` would have
/// to out-argue the enclosing `UIScrollView`'s pan recogniser, which can begin
/// underneath a highlight and cancel a drag mid-gesture — the effect that made
/// moving a bookmark stutter, jump, or stop halfway. Restricting a real
/// `UIPanGestureRecognizer` to the Pencil removes the argument: a finger never
/// moves the highlight, it scrolls the page as usual, and a finger tap still
/// selects the highlight so its chips can open.
///
/// The drag's starting rect is captured here (not in SwiftUI state): state
/// writes are applied on the next update pass, too late for the first
/// movement callback.
///
/// Either hand may drag: the Pencil moves an existing highlight (the same
/// rule the crop screen follows), and a finger still moves one too, because a
/// finger that starts on a highlight is not scrolling anywhere else.
/// It sits above the capture surface, so a Pencil stroke that begins inside an
/// existing highlight moves it instead of drawing a second one on top.
struct BookmarkDragSurface: UIViewRepresentable {
    /// The rect as it is right now, read at touch-down.
    var currentRect: () -> CGRect
    /// Movement since the drag started, in stable window coordinates, with
    /// the rect the drag began from.
    var onChanged: (CGSize, CGRect) -> Void
    /// Release after movement.
    var onEnded: () -> Void
    /// Release without movement.
    var onTap: () -> Void

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        apply(to: view)
        return view
    }

    func updateUIView(_ uiView: SurfaceView, context: Context) {
        apply(to: uiView)
    }

    private func apply(to view: SurfaceView) {
        view.currentRect = currentRect
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onTap = onTap
    }

    final class SurfaceView: UIView, UIGestureRecognizerDelegate {
        var currentRect: (() -> CGRect)?
        var onChanged: ((CGSize, CGRect) -> Void)?
        var onEnded: (() -> Void)?
        var onTap: (() -> Void)?

        private var pan: UIPanGestureRecognizer!
        private var tap: UITapGestureRecognizer!
        private var hasMoved = false
        private var startRect: CGRect = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false

            pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            // Both hands move an existing highlight. The Pencil used to fall
            // through to the capture surface and draw a fresh highlight over
            // the one being edited, which is why a highlight could never be
            // moved or resized with it.
            pan.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            pan.delegate = self
            addGestureRecognizer(pan)

            tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            // A finger tap still selects the highlight to reveal its chips.
            tap.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
                NSNumber(value: UITouch.TouchType.direct.rawValue)
            ]
            tap.delegate = self
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        /// Fill whatever SwiftUI proposes — a bare `UIView` reports a zero
        /// intrinsic size, which would leave the surface with no hit area.
        override func sizeThatFits(_ size: CGSize) -> CGSize { size }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            installRequirementIfNeeded()
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            // A pencil touch that starts here must be decided by this view's
            // pan before the page scroller may begin panning.
            if hit != nil { installRequirementIfNeeded() }
            return hit
        }

        private func installRequirementIfNeeded() {
            guard window != nil, let scroll = enclosingScrollView() else { return }
            scroll.panGestureRecognizer.require(toFail: pan)
        }

        private func enclosingScrollView() -> UIScrollView? {
            var node: UIView? = superview
            while let current = node {
                if let scroll = current as? UIScrollView { return scroll }
                node = current.superview
            }
            return nil
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                startRect = currentRect?() ?? .zero
                // Measure from here on, in a space that does not move with the
                // rectangle.
                recognizer.setTranslation(.zero, in: window)
                hasMoved = false
            case .changed:
                let point = recognizer.translation(in: window)
                let translation = CGSize(width: point.x, height: point.y)
                if !hasMoved, abs(translation.width) + abs(translation.height) > 1 {
                    hasMoved = true
                }
                guard hasMoved else { return }
                onChanged?(translation, startRect)
            case .ended, .cancelled, .failed:
                if hasMoved {
                    onEnded?()
                } else {
                    onTap?()
                }
                hasMoved = false
            default:
                break
            }
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            onTap?()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

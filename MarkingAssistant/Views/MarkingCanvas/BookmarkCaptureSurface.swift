import SwiftUI
import UIKit

/// Drag out a review highlight over whatever is on screen.
///
/// The Full Paper screen could use a plain SwiftUI `DragGesture` because the
/// page scroller's pan is switched off while the bookmark tool is active. The
/// question feed is a `List` whose pan cannot be switched off, so the drag has
/// to come from a recogniser that outranks it — the same tactic
/// `BookmarkDragSurface` uses for moving a highlight that already exists.
///
/// The finished rectangle is reported in this view's own points; the caller
/// converts it into page-normalized coordinates (the feed's crop knows which
/// band of the page it is showing).
struct BookmarkCaptureSurface: UIViewRepresentable {
    var onCreate: (CGRect) -> Void

    func makeUIView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.onCreate = onCreate
        return view
    }

    func updateUIView(_ view: CaptureView, context: Context) {
        view.onCreate = onCreate
    }

    final class CaptureView: UIView, UIGestureRecognizerDelegate {
        var onCreate: ((CGRect) -> Void)?

        private var pan: UIPanGestureRecognizer!
        private var start: CGPoint = .zero
        private var draft: CAShapeLayer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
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
            // A touch that starts here must be decided by this view's pan
            // before the enclosing list may start scrolling.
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
            let point = recognizer.location(in: self)
            switch recognizer.state {
            case .began:
                start = point
                showDraft(.zero)
            case .changed:
                showDraft(rect(to: point))
            case .ended, .cancelled, .failed:
                let rect = rect(to: point)
                hideDraft()
                // Ignore a tap: a highlight needs an area to be worth keeping.
                if rect.width > 24, rect.height > 24 {
                    onCreate?(rect)
                }
            default:
                break
            }
        }

        private func rect(to point: CGPoint) -> CGRect {
            CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
        }

        private func showDraft(_ rect: CGRect) {
            let layer = draft ?? makeDraftLayer()
            layer.path = UIBezierPath(
                roundedRect: rect,
                cornerRadius: 6
            ).cgPath
        }

        private func hideDraft() {
            draft?.removeFromSuperlayer()
            draft = nil
        }

        private func makeDraftLayer() -> CAShapeLayer {
            let layer = CAShapeLayer()
            layer.fillColor = UIColor(red: 0.98, green: 0.83, blue: 0.42, alpha: 0.18).cgColor
            layer.strokeColor = UIColor(red: 0.72, green: 0.52, blue: 0.04, alpha: 0.9).cgColor
            layer.lineWidth = 1.6
            layer.lineDashPattern = [6, 4]
            self.layer.addSublayer(layer)
            draft = layer
            return layer
        }

        /// A swipe up or down is the teacher scrolling the feed, not drawing
        /// a highlight. Only start capturing once the touch is moving sideways
        /// (or diagonally), so highlights don't cost the teacher navigation.
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) >= abs(velocity.y) * 0.6
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

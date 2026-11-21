import SwiftUI
import UIKit

/// Drag out a review highlight over whatever is on screen.
///
/// Only the Apple Pencil draws. A finger belongs to whatever is underneath —
/// the question feed is a `List` whose pan cannot be switched off, so a finger
/// must keep scrolling it. The Pencil never scrolls, which means a pencil-only
/// recogniser needs no scroll arbitration and no swipe-versus-draw heuristic:
/// any pencil stroke on empty paper means "draw a highlight". The same tactic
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
            // A finger must scroll the feed, never draw.
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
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
            // A pencil touch that starts here must be decided by this view's
            // pan before the enclosing list may start scrolling.
            if hit != nil { installRequirementIfNeeded() }
            return hit
        }

        /// Belt and braces: a finger is never eligible for `pan`, so this costs
        /// the scroll view nothing; it only guarantees that a pencil pan is
        /// resolved before the scroll view's pan may begin.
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

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

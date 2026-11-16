import SwiftUI
import UIKit

/// The divider between the marking canvas and the reference sidebar.
///
/// A UIKit pan on purpose. With a SwiftUI `DragGesture` the handle is
/// re-rendered by its own width change, and the gesture's translation starts
/// over from wherever the finger is at that moment — a 70pt drag arrived as
/// roughly 35. A `UIPanGestureRecognizer` keeps its own start point, and the
/// translation is read in window space, which never moves.
struct ResizeHandleSurface: UIViewRepresentable {
    /// Finger is down — capture the starting width here.
    var onBegan: () -> Void
    /// Horizontal movement since the drag began, in window coordinates.
    var onChanged: (CGFloat) -> Void
    /// Release.
    var onEnded: () -> Void

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        apply(to: view)
        return view
    }

    func updateUIView(_ uiView: SurfaceView, context: Context) {
        apply(to: uiView)
    }

    private func apply(to view: SurfaceView) {
        view.onBegan = onBegan
        view.onChanged = onChanged
        view.onEnded = onEnded
    }

    final class SurfaceView: UIView {
        var onBegan: (() -> Void)?
        var onChanged: ((CGFloat) -> Void)?
        var onEnded: (() -> Void)?

        private var pan: UIPanGestureRecognizer!

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false

            pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        /// Fill the proposed size — a bare `UIView` has no intrinsic size,
        /// which would leave the divider with nothing to grab.
        override func sizeThatFits(_ size: CGSize) -> CGSize { size }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                // Measure from here in a space the handle can't move with.
                recognizer.setTranslation(.zero, in: window)
                onBegan?()
            case .changed:
                onChanged?(recognizer.translation(in: window).x)
            case .ended, .cancelled, .failed:
                onEnded?()
            default:
                break
            }
        }
    }
}

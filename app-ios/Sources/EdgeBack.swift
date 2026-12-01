import SwiftUI
import UIKit

/// A swipe from the left screen edge calls `back`, also when the touch starts on the terminal.
/// The recognizer goes on the window, not in the web view: WebKit can hold back the recognizers in its view while
/// the page's touch handlers run. A swipe that does not start at the edge stays with the page.
struct EdgeBack: UIViewRepresentable {
    /// False when the swipe must stay with the page, for example when the web view can go back itself.
    let allowed: () -> Bool
    let back: () -> Void

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.edge.addTarget(context.coordinator, action: #selector(Coordinator.swiped(_:)))
        view.edge.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        view.edge.view?.removeGestureRecognizer(view.edge)
    }

    /// Puts the recognizer on the window that shows this view, and takes it off when the view goes.
    final class Anchor: UIView {
        let edge: UIScreenEdgePanGestureRecognizer = {
            let edge = UIScreenEdgePanGestureRecognizer()
            edge.edges = .left
            return edge
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            edge.view?.removeGestureRecognizer(edge)
            window?.addGestureRecognizer(edge)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: EdgeBack
        init(_ parent: EdgeBack) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            // A dialog that a closing screen drops leaves WebKit with no answer.
            if (recognizer.view as? UIWindow)?.rootViewController?.presentedViewController != nil { return false }
            return parent.allowed()
        }

        @objc func swiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let moved = recognizer.translation(in: view)
            if PhonePage.swipeGoesBack(dx: moved.x, dy: moved.y) { parent.back() }
        }
    }
}

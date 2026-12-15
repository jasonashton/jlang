import SwiftUI

struct ReadingTouchSurface: UIViewRepresentable {
    let popout: CGRect?
    let hold: (Bool) -> Void
    let dismissWord: () -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.popout = popout
        view.hold = hold
        view.dismissWord = dismissWord
    }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var popout: CGRect?
        var hold: ((Bool) -> Void)?
        var dismissWord: (() -> Void)?

        private weak var attachedWindow: UIWindow?
        private weak var tappedText: ReaderTextView?
        private var holdStart: CGPoint?
        private lazy var press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard attachedWindow !== window else { return }
            attachedWindow?.removeGestureRecognizer(press)
            attachedWindow?.removeGestureRecognizer(tap)
            attachedWindow = window
            guard let window else { return }

            press.minimumPressDuration = 0.30
            press.allowableMovement = 14
            press.delegate = self
            tap.delegate = self
            tap.cancelsTouchesInView = false
            tap.require(toFail: press)
            window.addGestureRecognizer(press)
            window.addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, window.rootViewController?.presentedViewController == nil,
                  bounds.contains(touch.location(in: self)),
                  popout?.contains(touch.location(in: window)) != true else { return false }
            if gestureRecognizer === tap {
                var view = touch.view
                while let current = view, !(current is ReaderTextView) { view = current.superview }
                tappedText = view as? ReaderTextView
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === tap && other is UITapGestureRecognizer
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            if let text = tappedText, text.activate(at: recognizer.location(in: text)) { return }
            dismissWord?()
        }

        @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
            let point = recognizer.location(in: self)
            switch recognizer.state {
            case .began:
                holdStart = point
                hold?(true)
            case .changed:
                if let start = holdStart, hypot(point.x - start.x, point.y - start.y) > 14 {
                    holdStart = nil
                    hold?(false)
                }
            case .ended, .cancelled, .failed:
                holdStart = nil
                hold?(false)
            default: break
            }
        }
    }
}

struct WordPopoutLayout: Layout {
    let anchor: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let margin: CGFloat = 12
        let gap: CGFloat = 8
        let width = max(1, min(270, bounds.width - 2 * margin))
        let cardProposal = ProposedViewSize(width: width, height: nil)
        let height = card.sizeThatFits(cardProposal).height

        let left = min(max(anchor.midX - width / 2, margin), bounds.width - width - margin)
        let above = anchor.minY - height - gap
        let below = anchor.maxY + gap
        let desired = above >= margin || below + height > bounds.height - margin ? above : below
        let top = max(margin, min(desired, bounds.height - height - margin))
        card.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + top), anchor: .topLeading, proposal: cardProposal)
    }
}

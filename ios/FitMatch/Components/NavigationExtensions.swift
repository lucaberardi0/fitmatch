import UIKit
import SwiftUI

// MARK: - Enable Native Interactive Pop Gesture (Swipe to Go Back)
// By default, hiding the system navigation back button (.navigationBarBackButtonHidden(true))
// disables UIKit's interactivePopGestureRecognizer. This extension restores smooth edge-swipe
// back gesture navigation across all NavigationStacks in the app.

extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1 else { return false }
        return transitionCoordinator?.isAnimated != true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Ensure edge swipe-to-go-back takes priority over nested horizontal scroll views/carousels
        return gestureRecognizer === interactivePopGestureRecognizer
    }
}

// MARK: - Reliable UIKit-Backed Scroll-to-Top Anchor

private final class ShopScrollAnchorProbeView: UIView {
    var onMovedToWindow: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onMovedToWindow?()
        }
    }
}

private struct ShopScrollToTopAnchor: UIViewRepresentable {
    let triggerToken: UUID?
    let isActive: Bool
    var onFallback: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = ShopScrollAnchorProbeView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.probeView = view
        let active = isActive
        view.onMovedToWindow = { [weak coordinator = context.coordinator] in
            coordinator?.syncScrollsToTop(isActive: active)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.probeView = uiView
        let active = isActive
        if let probe = uiView as? ShopScrollAnchorProbeView {
            probe.onMovedToWindow = { [weak coordinator = context.coordinator] in
                coordinator?.syncScrollsToTop(isActive: active)
            }
        }
        context.coordinator.syncScrollsToTop(isActive: isActive)
        context.coordinator.handleTrigger(
            token: triggerToken,
            isActive: isActive,
            onFallback: onFallback
        )
    }

    final class Coordinator {
        weak var probeView: UIView?
        private var lastHandledToken: UUID?

        func syncScrollsToTop(isActive: Bool) {
            guard let scrollView = findEnclosingVerticalScrollView() else { return }
            if scrollView.scrollsToTop != isActive {
                scrollView.scrollsToTop = isActive
            }
        }

        func handleTrigger(token: UUID?, isActive: Bool, onFallback: (() -> Void)?) {
            guard isActive, let token, token != lastHandledToken else { return }
            lastHandledToken = token

            guard let scrollView = findEnclosingVerticalScrollView() else {
                onFallback?()
                return
            }

            if scrollView.isDragging || scrollView.isTracking {
                scrollView.panGestureRecognizer.isEnabled = false
                scrollView.panGestureRecognizer.isEnabled = true
            }
            if scrollView.isDecelerating || scrollView.isDragging || scrollView.isTracking {
                scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            }

            DispatchQueue.main.async { [weak scrollView] in
                guard let scrollView else { return }
                let topY = -scrollView.adjustedContentInset.top
                if abs(scrollView.contentOffset.y - topY) > 1.0 {
                    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: topY), animated: true)
                }
            }
        }

        private func findEnclosingVerticalScrollView() -> UIScrollView? {
            var current = probeView?.superview
            var fallback: UIScrollView?
            while let view = current {
                if let scrollView = view as? UIScrollView {
                    let isHorizontalOnly = scrollView.alwaysBounceHorizontal
                        && !scrollView.alwaysBounceVertical
                        && scrollView.contentSize.height <= scrollView.bounds.height + 1
                    if !isHorizontalOnly {
                        return scrollView
                    }
                    if fallback == nil {
                        fallback = scrollView
                    }
                }
                current = view.superview
            }
            return fallback
        }
    }
}

extension View {
    func shopScrollToTopAnchor(
        triggerToken: UUID?,
        isActive: Bool = true,
        onFallback: (() -> Void)? = nil
    ) -> some View {
        background(alignment: .top) {
            ShopScrollToTopAnchor(
                triggerToken: triggerToken,
                isActive: isActive,
                onFallback: onFallback
            )
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
        }
    }
}

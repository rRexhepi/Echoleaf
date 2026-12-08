#if os(iOS)
import SwiftUI
import UIKit

struct PageCurlReaderContainer: UIViewControllerRepresentable {
    static let edgeTapWidth: CGFloat = 24

    let totalPages: Int
    @Binding var currentIndex: Int
    /// Toggling at runtime requires rebuilding — bump the SwiftUI `.id`.
    let useSpread: Bool
    let paperColor: UIColor
    let pageBuilder: (Int) -> AnyView
    let fillerBuilder: (Int) -> AnyView
    /// Escape hatch for imperative animated flips. Snap flips go through `currentIndex`.
    @Binding var flipController: ((Bool) -> Bool)?
    /// When false, PVC's built-in curl gestures are disabled and a custom
    /// horizontal pan instant-flips the page. Programmatic flips also
    /// drop the commit animation.
    var animationsEnabled: Bool = true
    /// The adaptive single-curl controller is retained across reflow. Its
    /// hosted pages must refresh when their content or leaf geometry changes.
    var contentVersion: ReaderCurlContentVersion?
    var protectedHorizontalRange: ClosedRange<CGFloat>?

    func makeUIViewController(context: Context) -> UIPageViewController {
        let options: [UIPageViewController.OptionsKey: Any] = useSpread
            ? [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.mid.rawValue)]
            : [:]
        let pvc = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: options
        )
        if useSpread { pvc.isDoubleSided = true }
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        // Some UIKit versions use white for the curl back face regardless
        // of the controller background. The front and fillers use the theme.
        pvc.view.backgroundColor = paperColor
        pvc.view.isOpaque = true
        context.coordinator.pageView = pvc.view
        if totalPages > 0 {
            setControllers(on: pvc, animated: false, direction: .forward)
        }
        // UITextView (HighlightableTextView) inside each page has greedy
        // selection recognizers that otherwise starve the curl pan; this
        // delegate makes the curl recognize alongside them.
        for g in pvc.gestureRecognizers {
            g.delegate = context.coordinator
        }
        // Standby instant-pan: replaces the built-in curl when animations
        // are off. The curl can't be turned off on `.pageCurl` itself, so
        // we disable PVC's gestures and route swipes through this one,
        // calling `setControllers(animated: false)` for an instant flip.
        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleInstantPan(_:))
        )
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        pvc.view.addGestureRecognizer(pan)
        context.coordinator.instantPan = pan
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleEdgeTap(_:))
        )
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        pvc.view.addGestureRecognizer(tap)
        context.coordinator.edgeTap = tap
        applyAnimationMode(to: pvc, coordinator: context.coordinator)
        // Deferred so the binding write happens after representable construction.
        DispatchQueue.main.async { [weak coord = context.coordinator] in
            guard let coord, coord.isActive else { return }
            flipController = { [weak coord] forward in coord?.flipPage(forward: forward) ?? false }
        }
        return pvc
    }

    static func dismantleUIViewController(_ pvc: UIPageViewController, coordinator: Coordinator) {
        coordinator.isActive = false
    }

    private func applyAnimationMode(to pvc: UIPageViewController, coordinator: Coordinator) {
        for g in pvc.gestureRecognizers {
            g.isEnabled = animationsEnabled
        }
        coordinator.instantPan?.isEnabled = !animationsEnabled
        coordinator.edgeTap?.isEnabled = !animationsEnabled
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        reconcile(pvc, coordinator: context.coordinator)
    }

    private func reconcile(_ pvc: UIPageViewController, coordinator: Coordinator) {
        // A user curl may be mid-flight (finger holding a half-turned page).
        // Refreshing the coordinator's `parent` snapshot, re-applying gesture
        // state, OR calling `setViewControllers` during that transition
        // corrupts the pageCurl's internal state — and re-renders are frequent
        // (narration-follow writes the bound index from 30 Hz audio ticks;
        // measured pagination updates geometry), so this overlap is real, not
        // theoretical. Touch NOTHING until the gesture finishes;
        // `didFinishAnimating` flips the flag and the next update reconciles.
        guard !coordinator.isUserTransitioning, !coordinator.isProgrammaticTurnInFlight else {
            if contentVersion != nil { coordinator.pendingParent = self }
            return
        }
        // Coordinator's `parent` is captured at init — refresh so toggles
        // (animationsEnabled, page count, content) reflect the latest snapshot.
        let contentChanged = coordinator.parent.contentVersion != contentVersion
        coordinator.parent = self
        applyAnimationMode(to: pvc, coordinator: coordinator)
        guard totalPages > 0 else { return }
        let safe = max(0, min(currentIndex, totalPages - 1))
        let visible = pvc.viewControllers?.compactMap { ($0 as? IndexedHostingController)?.pageIndex } ?? []
        let animated = coordinator.consumeAnimatedFlip() && !contentChanged
        let target = useSpread ? (safe / 2) * 2 : safe
        let firstShown = visible.first ?? target
        guard contentChanged || firstShown != target else { return }
        let direction: UIPageViewController.NavigationDirection = target > firstShown ? .forward : .reverse
        #if targetEnvironment(macCatalyst)
        let tracksTurn = animated
        #else
        let tracksTurn = animated && contentVersion != nil
        #endif
        let completion = tracksTurn ? coordinator.beginProgrammaticTurn(on: pvc) : nil
        setControllers(on: pvc, animated: animated, direction: direction, override: target, completion: completion)
    }

    private func setControllers(
        on pvc: UIPageViewController,
        animated: Bool,
        direction: UIPageViewController.NavigationDirection,
        override: Int? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let safe = max(0, min(override ?? currentIndex, totalPages - 1))
        if useSpread {
            // A `.mid`-spine pageCurl requires EXACTLY two view controllers
            // in every `setViewControllers` call — handing it one raises
            // NSInvalidArgumentException. Odd page counts therefore pair the
            // final page with a blank parchment filler.
            let leftIdx = (safe / 2) * 2
            pvc.setViewControllers(
                [makePage(at: leftIdx), makePage(at: leftIdx + 1)],
                direction: direction,
                animated: animated,
                completion: completion
            )
        } else {
            pvc.setViewControllers([makePage(at: safe)], direction: direction, animated: animated, completion: completion)
        }
    }

    private func makePage(at index: Int) -> IndexedHostingController {
        // Out-of-range at EITHER edge = a blank parchment filler. Crucially the
        // data source hands these back instead of nil, so a built-in pageCurl
        // tap/pan at a boundary can never assemble 0 view controllers — the
        // UIKit abort "The number of view controllers provided (0) doesn't
        // match the number required (1)". It also squares off an odd page
        // count's final spread. `didFinishAnimating` clamps the landing back
        // onto a real page, so the curl simply bounces at the ends.
        let content = index >= 0 && index < totalPages ? pageBuilder(index) : fillerBuilder(index)
        return IndexedHostingController(pageIndex: index, rootView: content, paperColor: paperColor)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: PageCurlReaderContainer
        weak var pageView: UIView?
        weak var instantPan: UIPanGestureRecognizer?
        weak var edgeTap: UITapGestureRecognizer?
        var isActive = true
        /// One-shot — consumed by the next `updateUIViewController` so
        /// chapter picks and progress restore still snap.
        private var pendingAnimatedFlip = false
        private(set) var isProgrammaticTurnInFlight = false
        var pendingParent: PageCurlReaderContainer?
        /// True from `willTransitionTo` until `didFinishAnimating` — i.e.
        /// while a gesture-driven curl owns the page controller. Binding
        /// reconciliation must not call `setViewControllers` in that window.
        private(set) var isUserTransitioning = false

        init(parent: PageCurlReaderContainer) {
            self.parent = parent
        }

        @objc func handleInstantPan(_ g: UIPanGestureRecognizer) {
            guard g.state == .ended, let view = g.view else { return }
            let dx = g.translation(in: view).x
            let threshold: CGFloat = 50
            if dx < -threshold {
                flipPage(forward: true)
            } else if dx > threshold {
                flipPage(forward: false)
            }
        }

        @objc func handleEdgeTap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            let p = g.location(in: view)
            let edge = PageCurlReaderContainer.edgeTapWidth
            if p.x < edge {
                flipPage(forward: false)
            } else if p.x > view.bounds.width - edge {
                flipPage(forward: true)
            }
        }

        @discardableResult
        func flipPage(forward: Bool) -> Bool {
            guard isActive, !isUserTransitioning, !isProgrammaticTurnInFlight else { return false }
            if parent.contentVersion != nil && pendingAnimatedFlip { return false }
            #if targetEnvironment(macCatalyst)
            if pendingAnimatedFlip { return false }
            #endif
            // Spread mode steps by two from the normalized LEFT index — a ±1
            // step lands on the odd half of the same visible pair, which the
            // reconciler normalizes straight back: every other key press or
            // edge tap became a silent no-op (that still suspended
            // narration-follow and force-saved progress).
            let target: Int
            if parent.useSpread {
                let left = (parent.currentIndex / 2) * 2
                target = forward ? left + 2 : left - 2
            } else {
                target = forward ? parent.currentIndex + 1 : parent.currentIndex - 1
            }
            guard target >= 0, target < parent.totalPages else { return false }
            pendingAnimatedFlip = parent.animationsEnabled
            parent.currentIndex = target
            return true
        }

        func consumeAnimatedFlip() -> Bool {
            let v = pendingAnimatedFlip
            pendingAnimatedFlip = false
            return v
        }

        func beginProgrammaticTurn(on controller: UIPageViewController) -> (Bool) -> Void {
            // A held arrow key can repeat while UIKit still owns the curl.
            isProgrammaticTurnInFlight = true
            return { @Sendable [weak self, weak controller] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isProgrammaticTurnInFlight = false
                    if let controller { self.reconcilePending(on: controller) }
                }
            }
        }

        private func reconcilePending(on controller: UIPageViewController) {
            guard isActive, let pending = pendingParent else { return }
            pendingParent = nil
            pending.reconcile(controller, coordinator: self)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? IndexedHostingController else { return nil }
            // Filler (never nil) below the first page — see `makePage`. A nil
            // here is what aborts a boundary curl; the filler lets it bounce
            // back via `didFinishAnimating`'s clamp instead.
            return parent.makePage(at: current.pageIndex - 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? IndexedHostingController else { return nil }
            // Filler (never nil) past the last page — see `makePage`.
            return parent.makePage(at: current.pageIndex + 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            isUserTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            let page = (pageViewController.viewControllers?.first as? IndexedHostingController)?.pageIndex
            // Defer everything out of this delegate callback. Calling
            // `setViewControllers` synchronously from inside `didFinishAnimating`
            // re-enters UIPageViewController's transition machinery and corrupts
            // it (the displayed page desyncs from the binding and gestures wedge).
            DispatchQueue.main.async {
                guard self.isActive else { return }
                self.isUserTransitioning = false
                defer { self.reconcilePending(on: pageViewController) }
                guard finished, completed, let page else { return }
                // A fold or new page sequence won while the gesture was in flight.
                if let pending = self.pendingParent, pending.contentVersion != self.parent.contentVersion { return }
                let landed = max(0, min(page, self.parent.totalPages - 1))
                if page != landed {
                    // Curled onto a boundary filler past an end. Snap straight
                    // back to the real page — the binding may already equal
                    // `landed` (we curled off the last real page), so a SwiftUI
                    // reconcile alone wouldn't replace the blank filler.
                    self.parent.setControllers(
                        on: pageViewController,
                        animated: false,
                        direction: .reverse,
                        override: landed
                    )
                }
                self.parent.currentIndex = landed
            }
        }

        // Allow the curl pan to coexist with UITextView's selection
        // gestures; otherwise the text view eats every touch.
        func gestureRecognizer(
            _ g: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        // Sustained long-press is text selection, not a curl.
        func gestureRecognizer(
            _ g: UIGestureRecognizer,
            shouldRequireFailureOf other: UIGestureRecognizer
        ) -> Bool {
            other is UILongPressGestureRecognizer
        }

        // Instant-pan only fires for mostly-horizontal motion so vertical
        // drags (e.g. text selection) still reach the text view.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === instantPan, let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }

        // UIKit and instant-turn taps own the same outer strip. Center
        // taps belong to text and the page backing surface.
        func gestureRecognizer(
            _ g: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard let container = pageView else { return true }
            let point = touch.location(in: container)
            if parent.protectedHorizontalRange?.contains(point.x) == true { return false }
            guard g is UITapGestureRecognizer else { return true }
            let edge = PageCurlReaderContainer.edgeTapWidth
            guard point.x < edge || point.x > container.bounds.width - edge else { return false }
            var v: UIView? = touch.view
            while let cur = v, cur !== container {
                if cur is UITextView || cur is UIControl { return false }
                v = cur.superview
            }
            return true
        }
    }
}

/// Subclass so the data source can recover `pageIndex` from a returned VC.
final class IndexedHostingController: UIHostingController<AnyView> {
    let pageIndex: Int

    init(pageIndex: Int, rootView: AnyView, paperColor: UIColor) {
        self.pageIndex = pageIndex
        super.init(rootView: rootView)
        view.backgroundColor = paperColor
        view.isOpaque = true
        view.layer.isOpaque = true
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
#endif

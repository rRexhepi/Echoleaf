#if os(iOS)
import InkAndEchoCore
import SwiftUI
import UIKit

struct PageCurlReaderContainer: UIViewControllerRepresentable {
    static let edgeTapWidth: CGFloat = 24
    static let dragTurnDistance: CGFloat = 50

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
    var curlCanvas: ReaderCurlCanvas?
    var turnActivityChanged: ((Bool) -> Void)?

    func makeUIViewController(context: Context) -> UIPageViewController {
        let options: [UIPageViewController.OptionsKey: Any] = useSpread
            ? [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.mid.rawValue)]
            : [:]
        let pvc = ReaderPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: options
        )
        pvc.transitionEnded = { [weak coordinator = context.coordinator, weak pvc] in
            guard let coordinator, let pvc else { return }
            coordinator.sizeTransitionEnded(on: pvc)
        }
        if useSpread { pvc.isDoubleSided = true }
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        // Some UIKit versions use white for the curl back face regardless
        // of the controller background. The front and fillers use the theme.
        applyPaper(to: pvc)
        context.coordinator.pageView = pvc.view
        // A retained controller can start hidden with no pages: the spread
        // one while the Duo shows a single page, the single one while it
        // shows the spread. Rotating a page view controller that holds no
        // view controllers aborts in UIKit, so both start with paper fillers.
        setControllers(on: pvc, animated: false, direction: .forward)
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
        if coordinator.isUserTransitioning || coordinator.isProgrammaticTurnInFlight {
            coordinator.parent.turnActivityChanged?(false)
        }
    }

    private func applyPaper(to pvc: UIPageViewController) {
        pvc.view.backgroundColor = curlCanvas == nil ? paperColor : .clear
        pvc.view.isOpaque = curlCanvas == nil
    }

    private func applyAnimationMode(to pvc: UIPageViewController, coordinator: Coordinator) {
        for g in pvc.gestureRecognizers {
            g.isEnabled = animationsEnabled && (curlCanvas == nil || !(g is UITapGestureRecognizer))
        }
        coordinator.instantPan?.isEnabled = !animationsEnabled
        // Use the same visible-edge handling for animated and instant spreads.
        coordinator.edgeTap?.isEnabled = !animationsEnabled || curlCanvas != nil
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        reconcile(pvc, coordinator: context.coordinator)
    }

    fileprivate func reconcile(_ pvc: UIPageViewController, coordinator: Coordinator) {
        // A user curl may be mid-flight (finger holding a half-turned page).
        // Refreshing the coordinator's `parent` snapshot, re-applying gesture
        // state, OR calling `setViewControllers` during that transition
        // corrupts the pageCurl's internal state — and re-renders are frequent
        // (narration-follow writes the bound index from 30 Hz audio ticks;
        // measured pagination updates geometry), so this overlap is real, not
        // theoretical. Defer UIKit changes until the transition finishes.
        guard !coordinator.isUserTransitioning, !coordinator.isProgrammaticTurnInFlight else {
            coordinator.deferUpdate(self)
            return
        }
        // Coordinator's `parent` is captured at init — refresh so toggles
        // (animationsEnabled, page count, content) reflect the latest snapshot.
        if coordinator.parent.paperColor != paperColor || (coordinator.parent.curlCanvas == nil) != (curlCanvas == nil) {
            applyPaper(to: pvc)
        }
        coordinator.parent = self
        applyAnimationMode(to: pvc, coordinator: coordinator)
        guard totalPages > 0 else { return }
        let safe = max(0, min(currentIndex, totalPages - 1))
        let shown = pvc.viewControllers?.first as? IndexedHostingController
        let target = useSpread ? (safe / 2) * 2 : safe
        // Curl only between pages of the same content: a reflow snaps.
        let animated = coordinator.consumeAnimatedFlip() && shown.map { !$0.isFiller && $0.content == pageContent } == true
        let firstShown = shown?.pageIndex ?? target
        guard !shows(safe, in: pvc) else { return }
        let direction: UIPageViewController.NavigationDirection = target > firstShown ? .forward : .reverse
        let completion = animated ? coordinator.beginProgrammaticTurn(on: pvc) : nil
        setControllers(on: pvc, animated: animated, direction: direction, override: target, completion: completion)
    }

    /// What this snapshot's pages are built from.
    fileprivate var pageContent: IndexedHostingController.Content {
        IndexedHostingController.Content(version: contentVersion, canvas: curlCanvas)
    }

    /// Whether the controller shows this snapshot's real pages at `index`.
    /// A paper filler there (a controller that started empty) or pages built
    /// for older content (a set UIKit dropped) still need replacing.
    fileprivate func shows(_ index: Int, in pvc: UIPageViewController) -> Bool {
        guard let shown = pvc.viewControllers?.first as? IndexedHostingController else { return false }
        return !shown.isFiller && shown.pageIndex == (useSpread ? (index / 2) * 2 : index) && shown.content == pageContent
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
        let isFiller = index < 0 || index >= totalPages
        let content = isFiller ? fillerBuilder(index) : pageBuilder(index)
        let page = IndexedHostingController(
            pageIndex: index, isFiller: isFiller, content: pageContent, rootView: content, paperColor: paperColor
        )
        if curlCanvas != nil {
            // Fill the entire native half, including its part of the crease.
            // UIKit can expose the whole controller on the back of a turn.
            page.safeAreaRegions = []
        }
        return page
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
        private var programmaticTurnIndex: Int?
        /// Bumped by each programmatic turn and its end, so a completion
        /// arriving after its turn was released does nothing.
        private var programmaticTurnID = 0
        var isProgrammaticTurnInFlight: Bool { programmaticTurnIndex != nil }
        private(set) var pendingParent: PageCurlReaderContainer?
        private var hasPendingJump = false
        /// True from `willTransitionTo` until `didFinishAnimating` — i.e.
        /// while a gesture-driven curl owns the page controller. Binding
        /// reconciliation must not call `setViewControllers` in that window.
        private(set) var isUserTransitioning = false
        private var userTurnStartIndex: Int?

        init(parent: PageCurlReaderContainer) {
            self.parent = parent
        }

        @objc func handleInstantPan(_ g: UIPanGestureRecognizer) {
            guard g.state == .ended, let view = g.view else { return }
            let dx = g.translation(in: view).x
            let threshold = PageCurlReaderContainer.dragTurnDistance
            if dx < -threshold {
                flipPage(forward: true)
            } else if dx > threshold {
                flipPage(forward: false)
            }
        }

        @objc func handleEdgeTap(_ g: UITapGestureRecognizer) {
            guard let view = g.view, let forward = edgeDirection(at: g.location(in: view), in: view) else { return }
            flipPage(forward: forward)
        }

        private func edgeDirection(at point: CGPoint, in view: UIView) -> Bool? {
            let edge = PageCurlReaderContainer.edgeTapWidth
            if let canvas = parent.curlCanvas {
                return canvas.edgeTurnsForward(at: point, width: edge)
            }
            if point.x < edge { return false }
            if point.x > view.bounds.width - edge { return true }
            return nil
        }

        @discardableResult
        func flipPage(forward: Bool) -> Bool {
            guard isActive, !isUserTransitioning, !isProgrammaticTurnInFlight else { return false }
            if pendingAnimatedFlip { return false }
            guard let target = flipTarget(forward: forward) else { return false }
            pendingAnimatedFlip = parent.animationsEnabled
            parent.currentIndex = target
            return true
        }

        private func flipTarget(forward: Bool) -> Int? {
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
            return (0..<parent.totalPages).contains(target) ? target : nil
        }

        func consumeAnimatedFlip() -> Bool {
            let v = pendingAnimatedFlip
            pendingAnimatedFlip = false
            return v
        }

        func deferUpdate(_ snapshot: PageCurlReaderContainer) {
            let turnIndex = programmaticTurnIndex ?? userTurnStartIndex
            pendingParent = snapshot
            // Remember navigation even if a later jump targets the original
            // page again. The snapshot's live binding supplies the latest target.
            if let turnIndex, snapshot.currentIndex != turnIndex {
                hasPendingJump = true
            }
        }

        func beginProgrammaticTurn(on controller: UIPageViewController) -> (Bool) -> Void {
            // A held arrow key can repeat while UIKit still owns the curl.
            programmaticTurnIndex = parent.currentIndex
            programmaticTurnID += 1
            let turn = programmaticTurnID
            parent.turnActivityChanged?(true)
            return { @Sendable [weak self, weak controller] _ in
                DispatchQueue.main.async {
                    guard let self, self.isActive, self.programmaticTurnID == turn else { return }
                    self.endProgrammaticTurn(on: controller)
                }
            }
        }

        private func endProgrammaticTurn(on controller: UIPageViewController?) {
            programmaticTurnIndex = nil
            programmaticTurnID += 1
            if !isUserTransitioning { parent.turnActivityChanged?(false) }
            if let controller { reconcilePending(on: controller) }
        }

        /// UIKit drops `setViewControllers` while the window rotates, which
        /// left the page blank (or built for the old layout) until the next
        /// turn. Apply the latest pages again once a size transition ends.
        func sizeTransitionEnded(on controller: UIPageViewController) {
            guard isActive else { return }
            guard let turn = programmaticTurnIndex else {
                // A finger holding a half-turned page: reconciling now would
                // defer the older parent over a newer pending update. The
                // gesture's end applies the pending one.
                if !isUserTransitioning { parent.reconcile(controller, coordinator: self) }
                return
            }
            // A dropped animated set may never call its completion, which
            // would defer every later update. A set UIKit applied shows its
            // pages and completes on its own.
            guard !parent.shows(turn, in: controller) else { return }
            if pendingParent == nil { pendingParent = parent }
            endProgrammaticTurn(on: controller)
        }

        private func reconcilePending(on controller: UIPageViewController) {
            guard isActive, !isUserTransitioning, !isProgrammaticTurnInFlight else { return }
            hasPendingJump = false
            guard let pending = pendingParent else { return }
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
            // A gesture overlapping a programmatic turn compares against the
            // latter's original target, even if a newer jump is already bound.
            userTurnStartIndex = programmaticTurnIndex ?? parent.currentIndex
            parent.turnActivityChanged?(true)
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
                defer {
                    self.userTurnStartIndex = nil
                    if !self.isProgrammaticTurnInFlight { self.parent.turnActivityChanged?(false) }
                    self.reconcilePending(on: pageViewController)
                }
                guard finished, completed, let page else { return }
                // A fold or new page sequence won while the gesture was in flight.
                if let pending = self.pendingParent,
                   pending.contentVersion != self.parent.contentVersion || pending.curlCanvas != self.parent.curlCanvas {
                    return
                }
                // A newer navigation action takes precedence over the landing
                // index during a drag.
                if self.hasPendingJump { return }
                if let start = self.userTurnStartIndex, self.parent.currentIndex != start { return }
                // A curl past either end bounces off the fillers and turns
                // nothing, so the place stays where it was: clamping to an
                // end page moved it (and the footer's percent) within the
                // spread, onto its other page.
                let last = self.parent.totalPages - 1
                let landed = (0..<self.parent.totalPages).contains(page)
                    ? page : max(0, min(self.parent.currentIndex, last))
                if page != landed {
                    // Curled onto a boundary filler past an end. Snap straight
                    // back to the real page — the binding may already equal
                    // `landed` (we curled off the last real page), so a SwiftUI
                    // reconcile alone wouldn't replace the blank filler.
                    if self.isProgrammaticTurnInFlight {
                        self.pendingParent = self.pendingParent ?? self.parent
                    } else {
                        self.parent.setControllers(
                            on: pageViewController,
                            animated: false,
                            direction: .reverse,
                            override: landed
                        )
                    }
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

        // Leave vertical drags to the text view. At the ends of a clipped
        // spread, keep the native pan from turning onto a filler spread.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, g === instantPan || parent.curlCanvas != nil else { return true }
            let v = pan.velocity(in: pan.view)
            guard abs(v.x) > abs(v.y) else { return false }
            if parent.curlCanvas != nil {
                return !isUserTransitioning && !isProgrammaticTurnInFlight && flipTarget(forward: v.x < 0) != nil
            }
            return true
        }

        // UIKit and instant-turn taps own the same outer strip. Center
        // taps belong to text and the page backing surface.
        func gestureRecognizer(
            _ g: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard let container = pageView else { return true }
            let point = touch.location(in: container)
            if let canvas = parent.curlCanvas, !canvas.acceptsTouch(at: point) { return false }
            if parent.protectedHorizontalRange?.contains(point.x) == true { return false }
            guard g is UITapGestureRecognizer else { return true }
            guard edgeDirection(at: point, in: container) != nil else { return false }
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
/// Reports the end of a size transition (rotation, resize, fold).
final class ReaderPageViewController: UIPageViewController {
    var transitionEnded: (() -> Void)?

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.transitionEnded?() }
    }
}

final class IndexedHostingController: UIHostingController<AnyView> {
    struct Content: Equatable {
        let version: ReaderCurlContentVersion?
        let canvas: ReaderCurlCanvas?
    }

    let pageIndex: Int
    /// Blank paper standing in outside the real pages.
    let isFiller: Bool
    /// The content and leaf geometry the page was built for.
    let content: Content

    init(
        pageIndex: Int, isFiller: Bool = false, content: Content = Content(version: nil, canvas: nil),
        rootView: AnyView, paperColor: UIColor
    ) {
        self.pageIndex = pageIndex
        self.isFiller = isFiller
        self.content = content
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

#if os(iOS)
import InkAndEchoCore
import SwiftUI
import UIKit

/// A hinge-aligned spread can't use UIKit's centered two-page spine.
/// Its resting pages remain live, and only the turning leaf gets a transform.
struct ReaderLeafPager: UIViewControllerRepresentable {
    let version: ReaderCurlContentVersion
    let leaves: ReaderLeaves?
    let totalPages: Int
    @Binding var currentIndex: Int
    @Binding var flipController: ((Bool) -> Bool)?
    let paperColor: UIColor
    let gutterColor: UIColor
    let animationsEnabled: Bool
    let page: (Int, ReaderLeafTurn.Side) -> AnyView
    let manualTurnChanged: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.update(self)
        DispatchQueue.main.async { [weak controller] in
            guard let controller, controller.configuration != nil else { return }
            flipController = { [weak controller] in controller?.flip(forward: $0) ?? false }
        }
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.reset()
        controller.configuration = nil
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        fileprivate var configuration: ReaderLeafPager?
        private var visibleSpread: Int?
        private var pages: [ReaderLeafTurn.Side: IndexedHostingController] = [:]
        private var turn: Turn?
        private var dragForward: Bool?
        private var displayLink: CADisplayLink?
        private var settling: Settle?
        private var progress: CGFloat = 0
        private let gutter = UIView()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.clipsToBounds = true
            gutter.isUserInteractionEnabled = false
            view.addSubview(gutter)

            let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.cancelsTouchesInView = false
            view.addGestureRecognizer(pan)

            let tap = UITapGestureRecognizer(target: self, action: #selector(tapEdge(_:)))
            tap.delegate = self
            tap.cancelsTouchesInView = false
            view.addGestureRecognizer(tap)
        }

        func update(_ next: ReaderLeafPager) {
            let geometryChanged = configuration?.version != next.version || configuration?.leaves != next.leaves
            let cancelForMotion = (turn != nil || dragForward != nil)
                && configuration?.animationsEnabled != next.animationsEnabled
            configuration = next
            view.backgroundColor = next.paperColor

            guard let leaves = next.leaves, next.totalPages > 0 else {
                gutter.isHidden = true
                reset()
                return
            }
            gutter.isHidden = false
            gutter.backgroundColor = next.gutterColor
            gutter.frame = CGRect(x: leaves.leftPaper.maxX, y: leaves.leftPaper.minY,
                                  width: leaves.right.minX - leaves.leftPaper.maxX, height: leaves.leftPaper.height)
            let spread = next.version.pairing.spread(containing: next.currentIndex)
            // Reflow, an explicit jump, or a changed motion preference has
            // priority over an in-flight turn on the old geometry.
            guard geometryChanged || cancelForMotion || visibleSpread != spread else { return }
            reset()
            let first = next.version.pairing.firstPage(in: spread)
            pages[.left] = host(first, side: .left, in: leaves.leftPaper, configuration: next)
            pages[.right] = host(first + 1, side: .right, in: leaves.right, configuration: next)
            visibleSpread = spread
        }

        fileprivate func reset() {
            dragForward = nil
            stopSettling()
            if let turn {
                remove(turn.back)
                remove(turn.revealed)
                turn.frontFace.removeFromSuperview()
                turn.backFace.removeFromSuperview()
                self.turn = nil
                configuration?.manualTurnChanged(false)
            }
            for page in pages.values { remove(page) }
            pages.removeAll()
            visibleSpread = nil
        }

        private func host(
            _ index: Int, side: ReaderLeafTurn.Side, in frame: CGRect, configuration: ReaderLeafPager
        ) -> IndexedHostingController {
            let page = IndexedHostingController(
                pageIndex: index, rootView: configuration.page(index, side), paperColor: configuration.paperColor
            )
            page.safeAreaRegions = []
            addChild(page)
            page.view.frame = frame
            page.view.clipsToBounds = true
            view.addSubview(page.view)
            page.didMove(toParent: self)
            return page
        }

        private func remove(_ page: IndexedHostingController) {
            page.willMove(toParent: nil)
            page.view.removeFromSuperview()
            page.removeFromParent()
        }

        private func plan(forward: Bool) -> ReaderLeafTurn? {
            guard let configuration, let visibleSpread else { return nil }
            return ReaderLeafTurn(
                spread: visibleSpread, forward: forward,
                pairing: configuration.version.pairing, pageCount: configuration.totalPages
            )
        }

        fileprivate func flip(forward: Bool) -> Bool {
            guard turn == nil, dragForward == nil, let configuration, let plan = plan(forward: forward) else {
                return false
            }
            if configuration.animationsEnabled {
                guard start(plan) else { return false }
                settle(completed: true)
            } else {
                configuration.currentIndex = plan.landingPage
            }
            return true
        }

        private func start(_ plan: ReaderLeafTurn) -> Bool {
            guard let configuration, let leaves = configuration.leaves, let front = pages[plan.source] else { return false }
            assert(front.pageIndex == plan.frontPage)
            let source = plan.source == .left ? leaves.leftPaper : leaves.right
            let destination = plan.source == .left ? leaves.right : leaves.leftPaper
            let revealed = host(plan.revealedPage, side: plan.source, in: source, configuration: configuration)
            revealed.view.isUserInteractionEnabled = false
            revealed.view.accessibilityElementsHidden = true
            let back = host(plan.backPage, side: plan.source.opposite, in: destination, configuration: configuration)

            let frontFace = LeafFace(content: front.view)
            let backFace = LeafFace(content: back.view)
            view.addSubview(frontFace)
            view.addSubview(backFace)
            turn = Turn(plan: plan, front: front, back: back, revealed: revealed,
                        frontFace: frontFace, backFace: backFace, leaves: leaves)
            configuration.manualTurnChanged(true)
            render(progress: 0)
            return true
        }

        private func render(progress: CGFloat) {
            guard let turn else { return }
            self.progress = progress
            let pose = turn.plan.pose(progress: progress, left: turn.leaves.leftPaper, right: turn.leaves.right)
            turn.frontFace.isHidden = pose.showsBack
            turn.backFace.isHidden = !pose.showsBack
            let visible = pose.showsBack ? turn.backFace : turn.frontFace
            let depth = max(1, view.bounds.width) * 1.6
            visible.place(pose, depth: depth, shade: 0.22 * sin(progress * .pi))
        }

        private func settle(completed: Bool) {
            let target: CGFloat = completed ? 1 : 0
            let duration = max(0.10, 0.42 * Double(abs(target - progress)))
            settling = Settle(from: progress, to: target, start: CACurrentMediaTime(), duration: duration)
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let settling else { return }
            let elapsed = min(1, max(0, (link.timestamp - settling.start) / settling.duration))
            let eased = CGFloat(1 - pow(1 - elapsed, 3))
            render(progress: settling.from + (settling.to - settling.from) * eased)
            if elapsed == 1 { finish(completed: settling.to == 1) }
        }

        private func stopSettling() {
            displayLink?.invalidate()
            displayLink = nil
            settling = nil
        }

        private func finish(completed: Bool) {
            stopSettling()
            guard let turn, let configuration else { return }
            let source = turn.plan.source
            let sourceFrame = source == .left ? turn.leaves.leftPaper : turn.leaves.right
            let destinationFrame = source == .left ? turn.leaves.right : turn.leaves.leftPaper
            if completed {
                if let stationary = pages[source.opposite] { remove(stationary) }
                remove(turn.front)
                view.addSubview(turn.back.view)
                turn.back.view.frame = destinationFrame
                turn.revealed.view.isUserInteractionEnabled = true
                turn.revealed.view.accessibilityElementsHidden = false
                pages[source] = turn.revealed
                pages[source.opposite] = turn.back
                visibleSpread = turn.plan.targetSpread
            } else {
                remove(turn.revealed)
                remove(turn.back)
                view.addSubview(turn.front.view)
                turn.front.view.frame = sourceFrame
            }
            turn.frontFace.removeFromSuperview()
            turn.backFace.removeFromSuperview()
            self.turn = nil
            // Only a completed turn commits the page. Restoring a cancelled
            // gesture leaves the binding and the reading anchor alone.
            if completed { configuration.currentIndex = turn.plan.landingPage }
            configuration.manualTurnChanged(false)
        }

        @objc private func drag(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: view).x
            let velocity = gesture.velocity(in: view).x
            switch gesture.state {
            case .began:
                let forward = velocity < 0
                guard let configuration, let plan = plan(forward: forward) else { return }
                dragForward = forward
                if configuration.animationsEnabled { _ = start(plan) }
            case .changed:
                guard let turn, let dragForward else { return }
                let width = dragForward ? turn.leaves.right.width : turn.leaves.leftPaper.width
                let direction: CGFloat = dragForward ? -1 : 1
                render(progress: min(1, max(0, direction * translation / max(1, width))))
            case .ended:
                guard let forward = dragForward else { return }
                dragForward = nil
                let direction: CGFloat = forward ? -1 : 1
                if let turn {
                    let width = forward ? turn.leaves.right.width : turn.leaves.leftPaper.width
                    let projected = direction * (translation + 0.16 * velocity)
                    settle(completed: projected >= 0.42 * width)
                } else if direction * translation > 50 {
                    _ = flip(forward: forward)
                }
            case .cancelled, .failed:
                dragForward = nil
                if turn != nil && settling == nil { settle(completed: false) }
            default: break
            }
        }

        @objc private func tapEdge(_ gesture: UITapGestureRecognizer) {
            _ = flip(forward: gesture.location(in: view).x > view.bounds.midX)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard turn == nil, dragForward == nil else { return false }
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: view)
            return abs(velocity.x) > abs(velocity.y) && plan(forward: velocity.x < 0) != nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let leaves = configuration?.leaves else { return false }
            let x = touch.location(in: view).x
            if (leaves.leftPaper.maxX...leaves.right.minX).contains(x) { return false }
            guard gesture is UITapGestureRecognizer else { return true }
            let edge = PageCurlReaderContainer.edgeTapWidth
            guard x < edge || x > view.bounds.width - edge else { return false }
            // Match the native pager. An edge tap on text or a control is
            // still owned by that content, including link and selection taps.
            var touched = touch.view
            while let node = touched, node !== view {
                if node is UITextView || node is UIControl { return false }
                touched = node.superview
            }
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UILongPressGestureRecognizer
        }

        func gestureRecognizer(
            _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }

        private struct Turn {
            let plan: ReaderLeafTurn
            let front: IndexedHostingController
            let back: IndexedHostingController
            let revealed: IndexedHostingController
            let frontFace: LeafFace
            let backFace: LeafFace
            let leaves: ReaderLeaves
        }

        private struct Settle {
            let from: CGFloat
            let to: CGFloat
            let start: CFTimeInterval
            let duration: CFTimeInterval
        }
    }
}

private final class LeafFace: UIView {
    private let content: UIView
    private let shading = CALayer()

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)
        layer.anchorPoint = .zero
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        addSubview(content)
        shading.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(shading)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func place(_ pose: ReaderLeafTurn.Pose, depth: CGFloat, shade: CGFloat) {
        let frame = pose.restFrame
        let local = frame.offsetBy(dx: -pose.pivotX, dy: -frame.midY)
        var transform = CATransform3DIdentity
        transform.m34 = -1 / depth
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = CGPoint(x: pose.pivotX, y: frame.midY)
        layer.transform = CATransform3DRotate(transform, pose.angle, 0, 1, 0)
        content.frame = local
        shading.frame = local
        shading.opacity = Float(shade)
        CATransaction.commit()
    }
}
#endif

import Foundation

/// A window-local reserved band. Its frame already includes system margins.
public struct ReaderDivision: Equatable, Sendable {
    public enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    public let frame: CGRect
    public let isActive: Bool

    public init(frame: CGRect, isActive: Bool = true) {
        self.frame = frame
        self.isActive = isActive
    }

    public var axis: Axis { frame.width > frame.height ? .horizontal : .vertical }

    /// The usable sides of the band. Inactive divisions can still define a
    /// spine with a minimum gutter. The input and results use the same space.
    public func split(_ bounds: CGRect, minimumGutter: CGFloat = 0) -> (first: CGRect, second: CGRect)? {
        let horizontal = axis == .horizontal
        let lower = horizontal ? bounds.minY : bounds.minX
        let upper = horizontal ? bounds.maxY : bounds.maxX
        let center = horizontal ? frame.midY : frame.midX
        let thickness = max(minimumGutter, horizontal ? frame.height : frame.width)
        let before = center - thickness / 2
        let after = center + thickness / 2
        guard before > lower, after < upper else { return nil }

        if horizontal {
            return (
                CGRect(x: bounds.minX, y: lower, width: bounds.width, height: before - lower),
                CGRect(x: bounds.minX, y: after, width: bounds.width, height: upper - after)
            )
        }
        return (
            CGRect(x: lower, y: bounds.minY, width: before - lower, height: bounds.height),
            CGRect(x: after, y: bounds.minY, width: upper - after, height: bounds.height)
        )
    }

    public func presentationRegion(in bounds: CGRect) -> CGRect {
        guard isActive, let sides = split(bounds) else { return bounds }
        switch axis {
        case .horizontal: return sides.first.height >= sides.second.height ? sides.first : sides.second
        case .vertical: return sides.first.width >= sides.second.width ? sides.first : sides.second
        }
    }
}

/// Converts physical text-page indices into visible spreads. A shifted
/// sequence starts with a blank left leaf and preserves reading order.
public struct ReaderPagePairing: Equatable, Sendable {
    private let shift: Int

    public init(rightPage: Int? = nil) {
        shift = rightPage?.isMultiple(of: 2) == true ? 1 : 0
    }

    public func spread(containing page: Int) -> Int { (page + shift) / 2 }

    public func firstPage(in spread: Int) -> Int { spread * 2 - shift }

    public func spreadCount(pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        return spread(containing: pageCount - 1) + 1
    }
}

/// The two faces of one turning leaf and the page it uncovers. Indices
/// outside the book represent blank paper at either end of the sequence.
public struct ReaderLeafTurn: Equatable, Sendable {
    public enum Side: Hashable, Sendable {
        case left, right

        public var opposite: Self { self == .left ? .right : .left }
    }

    public let source: Side
    public let targetSpread: Int
    public let frontPage: Int
    public let backPage: Int
    public let revealedPage: Int
    public let landingPage: Int

    public init?(spread: Int, forward: Bool, pairing: ReaderPagePairing, pageCount: Int) {
        let spreads = 0..<pairing.spreadCount(pageCount: pageCount)
        let target = spread + (forward ? 1 : -1)
        guard spreads.contains(spread), spreads.contains(target) else { return nil }

        let currentLeft = pairing.firstPage(in: spread)
        let targetLeft = pairing.firstPage(in: target)
        source = forward ? .right : .left
        targetSpread = target
        frontPage = currentLeft + (forward ? 1 : 0)
        backPage = targetLeft + (forward ? 0 : 1)
        revealedPage = targetLeft + (forward ? 1 : 0)
        landingPage = max(0, targetLeft)
    }

    public struct Pose: Equatable, Sendable {
        public let showsBack: Bool
        public let pivotX: CGFloat
        public let angle: CGFloat
        public let restFrame: CGRect
    }

    /// Both faces rotate about the center of the real gutter and meet edge-on
    /// halfway. Each opens onto its own resting width, even off-center.
    public func pose(progress: CGFloat, left: CGRect, right: CGRect) -> Pose {
        let showsBack = progress >= 0.5
        let side = showsBack ? source.opposite : source
        let rotation = (showsBack ? progress - 1 : progress) * CGFloat.pi
        return Pose(
            showsBack: showsBack,
            pivotX: (left.maxX + right.minX) / 2,
            angle: source == .right ? -rotation : rotation,
            restFrame: side == .left ? left : right
        )
    }
}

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
    /// Symmetric sides use the shorter distance to the band on both sides.
    public func split(
        _ bounds: CGRect, minimumGutter: CGFloat = 0, symmetric: Bool = false
    ) -> (first: CGRect, second: CGRect)? {
        let horizontal = axis == .horizontal
        var lower = horizontal ? bounds.minY : bounds.minX
        var upper = horizontal ? bounds.maxY : bounds.maxX
        let center = horizontal ? frame.midY : frame.midX
        let thickness = max(minimumGutter, horizontal ? frame.height : frame.width)
        let before = center - thickness / 2
        let after = center + thickness / 2
        guard before > lower, after < upper else { return nil }
        if symmetric {
            let side = min(before - lower, upper - after)
            lower = before - side
            upper = after + side
        }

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

    public func spread(in bounds: CGRect, minimumGutter: CGFloat, railWidth: CGFloat) -> ReaderLeaves? {
        guard axis == .vertical, let leaves = split(bounds, minimumGutter: minimumGutter, symmetric: true) else {
            return nil
        }
        let leftInset = leaves.first.minX - bounds.minX
        let rightInset = bounds.maxX - leaves.second.maxX
        // Use the other edge when it can fit the rail outside the paper.
        let railOnRight = leftInset < railWidth && rightInset >= railWidth
        let railMargin = railOnRight ? 0 : min(leaves.first.width, max(0, railWidth - leftInset))
        return ReaderLeaves(left: leaves.first, right: leaves.second, leftRailMargin: railMargin, railOnRight: railOnRight)
    }
}

public struct ReaderLeaves: Equatable, Sendable {
    public let left: CGRect
    public let right: CGRect
    public let leftRailMargin: CGFloat
    public let railOnRight: Bool

    public init(left: CGRect, right: CGRect, leftRailMargin: CGFloat = 0, railOnRight: Bool = false) {
        self.left = left
        self.right = right
        self.leftRailMargin = leftRailMargin
        self.railOnRight = railOnRight
    }

    public var narrowestWidth: CGFloat { min(left.width - leftRailMargin, right.width) }

    public var leftContent: CGRect {
        CGRect(x: leftRailMargin, y: 0, width: left.width - leftRailMargin, height: left.height)
    }

    public var spine: CGFloat { (left.maxX + right.minX) / 2 }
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

    /// The native mid-spine pager uses even/odd slot indices, including the
    /// leading blank slot when the outer page lands on the right on unfold.
    public func curlSlot(forPage page: Int) -> Int { page + shift }

    public func page(atCurlSlot slot: Int) -> Int { slot - shift }
}

/// Centers the native curl on the crease and keeps its edges at the paper.
public struct ReaderCurlCanvas: Equatable, Sendable {
    /// In viewport coordinates, before clipping.
    public let frame: CGRect
    /// The unclipped part of the canvas, in the native pager's coordinates.
    public let visibleBounds: CGRect
    /// The paper frames relative to their individual native half-controllers.
    public let leftPage: CGRect
    public let rightPage: CGRect
    /// The physical crease, in viewport coordinates.
    public let gutter: CGRect
    /// Room for page-turn gestures outside the native curl on each edge.
    public let leadingTurnStrip: CGRect
    public let trailingTurnStrip: CGRect

    public init(viewport: CGRect, leftPaper: CGRect, rightPaper: CGRect) {
        let spine = (leftPaper.maxX + rightPaper.minX) / 2
        let half = max(spine - leftPaper.minX, rightPaper.maxX - spine)
        frame = CGRect(x: spine - half, y: viewport.minY, width: half * 2, height: viewport.height)
        visibleBounds = viewport.intersection(frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        leftPage = leftPaper.offsetBy(dx: -frame.minX, dy: -frame.minY)
        rightPage = rightPaper.offsetBy(dx: -spine, dy: -frame.minY)
        gutter = CGRect(x: leftPaper.maxX, y: viewport.minY,
                        width: rightPaper.minX - leftPaper.maxX, height: viewport.height)
        leadingTurnStrip = CGRect(x: viewport.minX, y: viewport.minY,
                                  width: max(0, frame.minX - viewport.minX), height: viewport.height)
        trailingTurnStrip = CGRect(x: frame.maxX, y: viewport.minY,
                                   width: max(0, viewport.maxX - frame.maxX), height: viewport.height)
    }

    public func acceptsTouch(at point: CGPoint) -> Bool {
        let viewportX = point.x + frame.minX
        return visibleBounds.contains(point) && !(gutter.minX...gutter.maxX).contains(viewportX)
    }

    public func edgeTurnsForward(at point: CGPoint, width: CGFloat) -> Bool? {
        guard acceptsTouch(at: point) else { return nil }
        if point.x < visibleBounds.minX + width { return false }
        if point.x > visibleBounds.maxX - width { return true }
        return nil
    }
}

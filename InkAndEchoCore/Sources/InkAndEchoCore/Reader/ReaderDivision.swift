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

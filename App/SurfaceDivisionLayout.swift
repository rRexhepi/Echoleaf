import InkAndEchoCore
import SwiftUI

/// The two usable parts of a surface in its own layout coordinates.
struct SurfaceDivisionLayout: Layout {
    let first: CGRect
    let second: CGRect

    init?(geometry: GeometryProxy) {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        guard let sides = geometry.duoDivision()?.split(bounds) else { return nil }
        first = sides.first
        second = sides.second
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: second.maxX, height: second.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, [first, second]) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.midX, y: bounds.minY + frame.midY),
                anchor: .center,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }
}

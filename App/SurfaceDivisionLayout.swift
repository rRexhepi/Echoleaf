import SwiftUI

/// The two usable parts of a surface in its own layout coordinates.
struct SurfaceDivisionLayout: Layout {
    let first: CGRect
    let second: CGRect

    init?(size: CGSize, division: CGRect) {
        let bounds = CGRect(origin: .zero, size: size)
        let band = bounds.intersection(division)
        guard !band.isNull, !band.isEmpty else { return nil }

        if division.width >= division.height {
            first = CGRect(x: 0, y: 0, width: size.width, height: band.minY)
            second = CGRect(x: 0, y: band.maxY, width: size.width, height: size.height - band.maxY)
        } else {
            first = CGRect(x: 0, y: 0, width: band.minX, height: size.height)
            second = CGRect(x: band.maxX, y: 0, width: size.width - band.maxX, height: size.height)
        }
        guard !first.isEmpty, !second.isEmpty else { return nil }
    }

    init?(geometry: GeometryProxy) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        #if DEBUG
        if let pose = UserDefaults.standard.string(forKey: "debugDuoPose") {
            // Match the reader's synthetic crease while its geometry adapter is built separately.
            switch pose {
            case "book":
                self.init(size: geometry.size, division: CGRect(
                    x: geometry.size.width * 0.48 - 12, y: 0, width: 24, height: geometry.size.height
                ))
                return
            case "seated":
                self.init(size: geometry.size, division: CGRect(
                    x: 0, y: geometry.size.height * 0.46 - 12, width: geometry.size.width, height: 24
                ))
                return
            case "flat", "tent": return nil
            default: break
            }
        }
        #endif
        if #available(iOS 27.1, *), let region = geometry.reservedRegions(kind: .division).first {
            self.init(size: geometry.size, division: region.frame)
            return
        }
        #endif
        return nil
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

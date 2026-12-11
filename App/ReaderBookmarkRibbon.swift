import SwiftUI

/// A bookmark ribbon in a theme's style, at any size: the spine ribbon on a
/// spread, the paragraph's margin mark, a row's icon. Display only.
struct ReaderBookmarkRibbon: View {
    let style: ReaderBookmarkStyle
    /// Draws the finish flat whatever the settings say (previews of the fallback).
    var forcePlain = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Increase Contrast and Reduce Transparency draw Silk and Gilt as Flat.
    static func drawsFlat(contrast: ColorSchemeContrast, reduceTransparency: Bool) -> Bool {
        contrast == .increased || reduceTransparency
    }

    var body: some View {
        let stops = style.stops(plain: forcePlain || Self.drawsFlat(contrast: contrast, reduceTransparency: reduceTransparency))
        let shape = ReaderBookmarkShape(tip: style.tip)
        Group {
            if stops.count == 1 {
                shape.fill(ReaderCustomTheme.color(stops[0].rgb))
            } else {
                shape.fill(LinearGradient(
                    stops: stops.map { .init(color: ReaderCustomTheme.color($0.rgb), location: $0.location) },
                    startPoint: .leading, endPoint: .trailing
                ))
            }
        }
        .overlay {
            ReaderBookmarkDetail(tip: style.tip)
                .fill(ReaderCustomTheme.color(style.detail))
        }
        .accessibilityHidden(true)
    }
}

/// The ribbon's outline, cut at the bottom by its tip.
struct ReaderBookmarkShape: Shape {
    let tip: ReaderBookmarkStyle.Tip

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        return Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            switch tip {
            case .forked:
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - w * 0.60))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            case .pointed:
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - w * 0.70))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - w * 0.70))
            case .straight:
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            case .leaf:
                // An Echoleaf tip: the sides run full width, then curve to a point.
                let base = rect.maxY - w * 1.25
                let tipPoint = CGPoint(x: rect.midX + w * 0.06, y: rect.maxY)
                path.addLine(to: CGPoint(x: rect.maxX, y: base))
                path.addCurve(
                    to: tipPoint,
                    control1: CGPoint(x: rect.maxX, y: base + w * 0.60),
                    control2: CGPoint(x: rect.midX + w * 0.30, y: rect.maxY - w * 0.18)
                )
                path.addCurve(
                    to: CGPoint(x: rect.minX, y: base),
                    control1: CGPoint(x: rect.midX - w * 0.32, y: rect.maxY - w * 0.26),
                    control2: CGPoint(x: rect.minX, y: base + w * 0.55)
                )
            }
            path.closeSubpath()
        }
    }
}

/// The stitch line across a straight end and the vein down a leaf.
struct ReaderBookmarkDetail: Shape {
    let tip: ReaderBookmarkStyle.Tip

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        // Too small to read on the margin mark.
        guard w >= 12 else { return Path() }
        let line = w * 0.08
        let stroke = StrokeStyle(lineWidth: line, lineCap: .round, dash: tip == .straight ? [line * 2.2, line * 1.6] : [])
        return Path { path in
            switch tip {
            case .straight:
                let y = rect.maxY - w * 0.40
                path.move(to: CGPoint(x: rect.minX + w * 0.12, y: y))
                path.addLine(to: CGPoint(x: rect.maxX - w * 0.12, y: y))
            case .leaf:
                path.move(to: CGPoint(x: rect.midX, y: rect.maxY - w * 1.40))
                path.addQuadCurve(
                    to: CGPoint(x: rect.midX + w * 0.05, y: rect.maxY - w * 0.14),
                    control: CGPoint(x: rect.midX - w * 0.04, y: rect.maxY - w * 0.70)
                )
            case .forked, .pointed:
                break
            }
        }
        .strokedPath(stroke)
    }
}

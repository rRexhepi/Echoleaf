import SwiftUI
import XCTest
@testable import InkAndEcho

/// Renders the C18 contact sheets for review. Runs only with
/// TEST_RUNNER_C18_SHEET=1 and writes PNGs to the test host's temporary folder.
@MainActor
final class ReaderBookmarkContactSheetTests: XCTestCase {
    private struct Row: Identifiable {
        let label: String
        let palette: ReaderPalette
        let style: ReaderBookmarkStyle
        var id: String { label }
    }

    private static let excerpt = "Every afternoon, as they were coming from school, the children used to go and play in the Giant’s garden."

    func testRenderContactSheets() throws {
        guard ProcessInfo.processInfo.environment["C18_SHEET"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_C18_SHEET=1 to render the contact sheets.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("c18", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var rows: [Row] = ReaderTheme.allCases.filter { $0 != .system }.map { theme in
            row(theme.title + (theme == .custom ? " (default)" : ""), theme: theme, scheme: .light)
        }
        rows.append(row("Match Device, light", theme: .system, scheme: .light))
        rows.append(row("Match Device, dark", theme: .system, scheme: .dark))

        try write(themeSheet(Array(rows.prefix(7)), title: "Bookmarks by theme (1 of 2)"), to: folder, name: "c18-themes-1.png")
        try write(themeSheet(Array(rows.dropFirst(7)), title: "Bookmarks by theme (2 of 2)"), to: folder, name: "c18-themes-2.png")
        try write(shapesSheet, to: folder, name: "c18-shapes-finishes.png")
        try write(fallbackSheet, to: folder, name: "c18-contrast-fallback.png")
        print("C18 contact sheets: \(folder.path)")
    }

    private func row(_ label: String, theme: ReaderTheme, scheme: ColorScheme) -> Row {
        Row(label: label, palette: ReaderPalette(theme: theme, scheme: scheme),
            style: ReaderPalette(theme: theme, scheme: scheme).bookmark)
    }

    // MARK: Sheets

    private func themeSheet(_ rows: [Row], title: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.weight(.semibold))
            Text("Left: Duo spread at the spine (ribbon 18 × 176 pt, as C15 draws it on a full-height leaf). Right: iPhone page (top-bar button filled, margin mark). Contrast is against the theme's paper; \"min\" is the finish's lowest stop.")
                .font(.footnote).foregroundStyle(.secondary).frame(width: 760, alignment: .leading)
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 16) {
                        self.duoTile(row)
                        self.phoneTile(row)
                    }
                    Text(self.caption(row)).font(.callout.monospaced())
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.93))
        .foregroundStyle(Color.black)
    }

    private var shapesSheet: some View {
        let papers: [(String, ReaderTheme)] = [("Parchment", .paper), ("Midnight Blue", .midnight)]
        let color: [ReaderTheme: (UInt32, String)] = [.paper: (0x8E2F2A, "Oxblood"), .midnight: (0xEBC177, "Gold")]
        return VStack(alignment: .leading, spacing: 18) {
            Text("Four shapes × three finishes").font(.title2.weight(.semibold))
            Text("Ribbon at spread size (18 × 176 pt, top shown) and the margin mark (8 × 13 pt) beside it, on a light and a dark paper.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(papers, id: \.0) { name, theme in
                let palette = ReaderPalette(theme: theme, scheme: .light)
                let paper = ReaderCustomTheme.rgb(palette.paper)
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(name) paper, \(color[theme]!.1)").font(.headline)
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(ReaderBookmarkStyle.Finish.allCases) { finish in
                            VStack(spacing: 6) {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(ReaderBookmarkStyle.Tip.allCases) { tip in
                                        let style = ReaderBookmarkStyle(
                                            tip: tip, color: color[theme]!.0, colorName: color[theme]!.1,
                                            finish: finish, paper: paper
                                        )
                                        VStack(spacing: 6) {
                                            HStack(alignment: .bottom, spacing: 8) {
                                                ReaderBookmarkRibbon(style: style)
                                                    .frame(width: 18, height: 176)
                                                    .shadow(color: .black.opacity(0.30), radius: 3, x: 2, y: 2)
                                                ReaderBookmarkRibbon(style: style).frame(width: 8, height: 13)
                                            }
                                            Text(tip.title).font(.caption2).foregroundStyle(palette.ink)
                                        }
                                    }
                                }
                                Text(finish.title).font(.caption.weight(.semibold)).foregroundStyle(palette.ink)
                            }
                            .padding(10)
                            .background(palette.paper)
                        }
                    }
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.93))
        .foregroundStyle(Color.black)
    }

    private var fallbackSheet: some View {
        let themes: [ReaderTheme] = [.paper, .white, .sage, .mist, .blush, .slate, .midnight]
        return VStack(alignment: .leading, spacing: 18) {
            Text("Increase Contrast / Reduce Transparency").font(.title2.weight(.semibold))
            Text("Each Silk and Gilt theme as drawn normally (left) and with either setting on (right): the finish drops to Flat in the same colour.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                ForEach(themes) { theme in
                    let palette = ReaderPalette(theme: theme, scheme: .light)
                    let style = ReaderPalette(theme: theme, scheme: .light).bookmark
                    VStack(spacing: 6) {
                        HStack(alignment: .top, spacing: 10) {
                            ReaderBookmarkRibbon(style: style).frame(width: 18, height: 176)
                            ReaderBookmarkRibbon(style: style, forcePlain: true).frame(width: 18, height: 176)
                        }
                        HStack(spacing: 10) {
                            ReaderBookmarkRibbon(style: style).frame(width: 8, height: 13)
                            ReaderBookmarkRibbon(style: style, forcePlain: true).frame(width: 8, height: 13)
                        }
                        Text(theme.title).font(.caption2).foregroundStyle(palette.ink)
                        Text(style.finish.title + " → Flat").font(.caption2).foregroundStyle(palette.muted)
                    }
                    .padding(12)
                    .background(palette.paper)
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.93))
        .foregroundStyle(Color.black)
    }

    // MARK: Tiles

    /// A crop of a Duo spread around the top of the spine.
    private func duoTile(_ row: Row) -> some View {
        let palette = row.palette
        let leaf: CGFloat = 200
        let gap: CGFloat = 18
        let bar: CGFloat = 40
        return ZStack(alignment: .topLeading) {
            palette.paper
            HStack(spacing: gap) {
                leafText(palette, marked: false)
                    .frame(width: leaf - 44, alignment: .leading)
                    .padding(.leading, 24).padding(.trailing, 20)
                leafText(palette, marked: true, style: row.style)
                    .frame(width: leaf - 44, alignment: .leading)
                    .padding(.leading, 20).padding(.trailing, 24)
            }
            .padding(.top, bar + 20)
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, palette.ink.opacity(0.10)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 24)
                Spacer().frame(width: gap - 6)
                LinearGradient(colors: [palette.ink.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 24)
            }
            .offset(x: leaf - 21)
            palette.chrome.frame(height: bar)
                .overlay(alignment: .bottom) { palette.line.frame(height: 1) }
            ReaderBookmarkRibbon(style: row.style)
                .frame(width: 18, height: 176)
                .shadow(color: .black.opacity(0.30), radius: 3, x: 2, y: 2)
                .offset(x: leaf + gap / 2 - 9, y: bar)
        }
        .frame(width: leaf * 2 + gap, height: 250)
        .clipped()
    }

    /// A crop of an iPhone page: the top bar's filled button and a marked paragraph.
    private func phoneTile(_ row: Row) -> some View {
        let palette = row.palette
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Image(systemName: "chevron.left").foregroundStyle(palette.accent)
                Spacer()
                Image(systemName: "bookmark.fill").foregroundStyle(row.style.swiftUIColor)
                Image(systemName: "textformat.size").foregroundStyle(palette.accent)
            }
            .font(.system(size: 17, weight: .medium))
            .padding(.horizontal, 18)
            .frame(height: 44)
            .background(palette.chrome)
            .overlay(alignment: .bottom) { palette.line.frame(height: 1) }
            leafText(palette, marked: true, style: row.style)
                .padding(.horizontal, 24)
                .padding(.top, 18)
            Spacer(minLength: 0)
        }
        .frame(width: 320, height: 250)
        .background(palette.paper)
        .clipped()
    }

    private func leafText(_ palette: ReaderPalette, marked: Bool, style: ReaderBookmarkStyle? = nil) -> some View {
        Text(Self.excerpt)
            .font(Font(ReaderFont.literata.uiFont(size: 18)))
            .lineSpacing(5)
            .foregroundStyle(palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .topLeading) {
                if marked, let style {
                    // ParagraphRow's margin: trailing edge 2 pt before the text, 2 pt down.
                    ReaderBookmarkRibbon(style: style)
                        .frame(width: 8, height: 13)
                        .offset(x: -10, y: 2)
                }
            }
    }

    private func caption(_ row: Row) -> String {
        let style = row.style
        let ratio = ReaderCustomTheme.contrast(style.color, style.paper)
        let lowest = style.stops().map { ReaderCustomTheme.contrast($0.rgb, style.paper) }.min() ?? ratio
        let name = row.label.hasPrefix("Custom") ? "Match accent" : style.colorName
        return "\(row.label) · \(style.tip.title) · \(name) #\(String(format: "%06X", style.color)) · \(style.finish.title) · "
            + String(format: "%.2f:1 (min %.2f:1)", ratio, lowest)
    }

    private func write(_ view: some View, to folder: URL, name: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name))
    }
}

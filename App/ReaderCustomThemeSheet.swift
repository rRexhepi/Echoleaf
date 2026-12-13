import SwiftUI
import UIKit

struct ReaderCustomThemeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReaderCustomTheme
    @State private var showingPresets = false
    let font: ReaderFont
    let scaledSize: CGFloat
    let palette: ReaderPalette
    let onApply: (ReaderCustomTheme) -> Void

    init(
        draft: ReaderCustomTheme, font: ReaderFont, scaledSize: CGFloat,
        palette: ReaderPalette, onApply: @escaping (ReaderCustomTheme) -> Void
    ) {
        _draft = State(initialValue: draft)
        self.font = font
        self.scaledSize = scaledSize
        self.palette = palette
        self.onApply = onApply
    }

    var body: some View {
        let previewPalette = draft.palette
        NavigationStack {
            Form {
                Section("Preview") {
                    preview(previewPalette)
                        .listRowInsets(EdgeInsets())
                }
                .listRowBackground(palette.paper)
                .listRowSeparatorTint(palette.line)
                Section("Colors") {
                    startFromButton
                    ColorPicker("Page", selection: colorBinding(\.page), supportsOpacity: false)
                        .accessibilityIdentifier("reader.custom.page")
                    ColorPicker("Text", selection: colorBinding(\.text), supportsOpacity: false)
                        .accessibilityIdentifier("reader.custom.text")
                    Toggle("Set accent color", isOn: Binding(
                        get: { draft.accent != nil },
                        set: { draft.accent = $0 ? ReaderCustomTheme.rgb(previewPalette.accent) : nil }
                    ))
                    if let accent = draft.accent {
                        ColorPicker("Accent", selection: Binding(
                            get: { draft.accent.map(ReaderCustomTheme.color) ?? previewPalette.accent },
                            set: { draft.accent = ReaderCustomTheme.rgb($0) }
                        ), supportsOpacity: false)
                        .accessibilityIdentifier("reader.custom.accent")
                        if accent != ReaderCustomTheme.rgb(previewPalette.accent) {
                            Text("The preview adjusts the accent for readability.")
                                .font(.footnote)
                                .foregroundStyle(palette.muted)
                        }
                    }
                }
                .listRowBackground(palette.chrome)
                .listRowSeparatorTint(palette.line)
                bookmarkSection(previewPalette)
                    .listRowBackground(palette.chrome)
                    .listRowSeparatorTint(palette.line)
                Section("Readability") {
                    LabeledContent("Text contrast") {
                        Text("\(draft.status.label) · \(draft.contrast.formatted(.number.precision(.fractionLength(2)).rounded(rule: .down))):1")
                    }
                    .accessibilityIdentifier("reader.custom.contrast")
                    if draft.status != .good {
                        Text(draft.status == .low
                             ? "These colors may be difficult to read."
                             : "Choose colors with at least 3:1 contrast to apply. The preview shows repaired text.")
                            .font(.footnote)
                        Button("Fix contrast") { draft.text = draft.fixedText }
                    }
                }
                .listRowBackground(palette.chrome)
                .listRowSeparatorTint(palette.line)
            }
            .scrollContentBackground(.hidden)
            .background(palette.paper)
            .navigationTitle("Custom Theme")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showingPresets) { presets }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(draft)
                        dismiss()
                    }
                    .disabled(!draft.canSave)
                }
            }
        }
        .readerAppearance(palette)
        .presentationBackground(palette.paper)
        .onKeyPress(.escape) {
            if showingPresets { showingPresets = false } else { dismiss() }
            return .handled
        }
        .accessibilityAction(.escape) {
            if showingPresets { showingPresets = false } else { dismiss() }
        }
    }

    private var startFromButton: some View {
        Button {
            showingPresets = true
        } label: {
            HStack {
                Text("Start from")
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.muted)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("reader.custom.startFrom")
    }

    private var presets: some View {
        List(ReaderTheme.allCases.filter { $0 != .system && $0 != .custom }) { theme in
            Button(theme.title) {
                // A preset sets the colours; the bookmark choices stay.
                var next = ReaderCustomTheme(startingFrom: ReaderPalette(theme: theme, scheme: .light))
                next.bookmarkTip = draft.bookmarkTip
                next.bookmarkColor = draft.bookmarkColor
                next.bookmarkFinish = draft.bookmarkFinish
                draft = next
                showingPresets = false
            }
            .accessibilityIdentifier("reader.custom.preset.\(theme.rawValue)")
            .listRowBackground(palette.chrome)
            .listRowSeparatorTint(palette.line)
        }
        .scrollContentBackground(.hidden)
        .background(palette.paper)
        .navigationTitle("Start from")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func colorBinding(_ keyPath: WritableKeyPath<ReaderCustomTheme, UInt32>) -> Binding<Color> {
        Binding(
            get: { ReaderCustomTheme.color(draft[keyPath: keyPath]) },
            set: { draft[keyPath: keyPath] = ReaderCustomTheme.rgb($0) }
        )
    }

    private func preview(_ palette: ReaderPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("The Selfish Giant", systemImage: "book")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.chrome)
                .overlay(alignment: .bottom) { palette.line.frame(height: 1).accessibilityHidden(true) }
            ReaderCustomThemePreview(palette: palette, font: font, scaledSize: scaledSize)
                .overlay(alignment: .topLeading) {
                    // The paragraph's margin mark, as `ParagraphRow` draws it.
                    ReaderBookmarkRibbon(style: palette.bookmark)
                        .frame(width: 8, height: 13)
                        .offset(x: -10, y: 2)
                }
                .padding(.leading, 20)
                .padding(.trailing, 44)
                .padding(.vertical, 16)
        }
        .background(palette.paper)
        .overlay(alignment: .topTrailing) {
            ReaderBookmarkRibbon(style: palette.bookmark)
                .frame(width: 14, height: 72)
                .shadow(color: .black.opacity(0.30), radius: 2, x: 1, y: 1)
                .padding(.trailing, 18)
                .accessibilityRepresentation {
                    Image(systemName: "bookmark.fill")
                        .accessibilityLabel("Bookmark: \(palette.bookmark.accessibilityDescription)")
                        .accessibilityIdentifier("reader.custom.bookmark.preview")
                }
        }
    }

    // MARK: Bookmark

    private func bookmarkSection(_ previewPalette: ReaderPalette) -> some View {
        let style = previewPalette.bookmark
        return Section("Bookmark") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Shape")
                // Four, two or one to a row: the most that lets every caption fit whole.
                ViewThatFits(in: .horizontal) {
                    shapeRows(perRow: 4, style: style)
                    shapeRows(perRow: 2, style: style)
                    shapeRows(perRow: 1, style: style)
                }
            }
            .accessibilityElement(children: .contain)
            VStack(alignment: .leading, spacing: 8) {
                Text("Color")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 10)], alignment: .leading, spacing: 10) {
                    colorOption(nil, fill: previewPalette.accent, name: "Match accent")
                    ForEach(ReaderBookmarkStyle.swatches) { swatch in
                        // Shown as it draws on this page, after the 3:1 adjustment.
                        let drawn = ReaderBookmarkStyle(
                            tip: style.tip, color: swatch.rgb, colorName: swatch.name, finish: style.finish, paper: draft.page
                        ).color
                        colorOption(swatch.rgb, fill: ReaderCustomTheme.color(drawn), name: swatch.name)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            ColorPicker(selection: Binding(
                get: { Self.bookmarkPickerColor(chosen: draft.bookmarkColor, style: style) },
                set: { draft.bookmarkColor = ReaderCustomTheme.rgb($0) }
            ), supportsOpacity: false) {
                HStack {
                    Text("Custom…")
                    if isCustomBookmarkColor {
                        Spacer()
                        Image(systemName: "checkmark").foregroundStyle(palette.accent).accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel("Custom bookmark color")
            .accessibilityValue(isCustomBookmarkColor ? "Selected" : "")
            .accessibilityIdentifier("reader.custom.bookmark.customColor")
            if let chosen = draft.bookmarkColor, chosen != style.color {
                Text("The preview adjusts the bookmark color so it stands out on the page.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Finish")
                // Buttons rather than a segmented Picker, whose segments
                // read only their titles to VoiceOver.
                HStack(spacing: 0) {
                    ForEach(ReaderBookmarkStyle.Finish.allCases) { finish in
                        finishOption(finish)
                    }
                }
                // Every segment as tall as the tallest, at any text size.
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func finishOption(_ finish: ReaderBookmarkStyle.Finish) -> some View {
        let selected = draft.bookmarkFinish == finish
        let first = finish == ReaderBookmarkStyle.Finish.allCases.first
        let last = finish == ReaderBookmarkStyle.Finish.allCases.last
        return Button {
            draft.bookmarkFinish = finish
        } label: {
            // Each segment carries its piece of the track, 2 pt around the
            // pill, so the track grows with the text. The tap area is at
            // least 44 pt tall either way.
            Text(finish.title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.ink : palette.muted)
                .frame(maxWidth: .infinity, minHeight: 32, maxHeight: .infinity)
                .background(selected ? palette.paper : .clear, in: .rect(cornerRadius: 7))
                .padding(.vertical, 2)
                .padding(.leading, first ? 2 : 1)
                .padding(.trailing, last ? 2 : 1)
                .background(palette.line, in: UnevenRoundedRectangle(
                    topLeadingRadius: first ? 9 : 0, bottomLeadingRadius: first ? 9 : 0,
                    bottomTrailingRadius: last ? 9 : 0, topTrailingRadius: last ? 9 : 0
                ))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(finish.title) finish")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader.custom.bookmark.finish.\(finish.rawValue)")
    }

    /// What the Custom picker shows: the color chosen, not the one drawn after
    /// the 3:1 adjustment, so a drag does not snap and the notice below stays.
    /// Until one is chosen it shows the color the bookmark is drawn in.
    static func bookmarkPickerColor(chosen: UInt32?, style: ReaderBookmarkStyle) -> Color {
        chosen.map(ReaderCustomTheme.color) ?? style.swiftUIColor
    }

    private var isCustomBookmarkColor: Bool {
        guard let chosen = draft.bookmarkColor else { return false }
        return !ReaderBookmarkStyle.swatches.contains { $0.rgb == chosen }
    }

    private func shapeRows(perRow: Int, style: ReaderBookmarkStyle) -> some View {
        let tips = ReaderBookmarkStyle.Tip.allCases
        return VStack(spacing: 10) {
            ForEach(Array(stride(from: 0, to: tips.count, by: perRow)), id: \.self) { start in
                HStack(spacing: 10) {
                    ForEach(tips[start..<min(start + perRow, tips.count)]) { tip in
                        shapeOption(tip, style: style)
                    }
                }
            }
        }
    }

    private func shapeOption(_ tip: ReaderBookmarkStyle.Tip, style: ReaderBookmarkStyle) -> some View {
        let selected = draft.bookmarkTip == tip
        return Button {
            draft.bookmarkTip = tip
        } label: {
            VStack(spacing: 4) {
                ReaderBookmarkRibbon(style: ReaderBookmarkStyle(
                    tip: tip, color: style.color, colorName: style.colorName, finish: style.finish, paper: style.paper
                ))
                .frame(width: 14, height: 40)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(ReaderCustomTheme.color(style.paper), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? palette.accent : palette.line, lineWidth: selected ? 2 : 1)
                }
                // Every option as wide as the widest caption, so the row's
                // ideal width says whether all four words fit.
                ZStack {
                    ForEach(ReaderBookmarkStyle.Tip.allCases) { Text($0.title).hidden() }
                    Text(tip.title)
                        .foregroundStyle(selected ? palette.ink : palette.muted)
                }
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tip.title) shape")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader.custom.bookmark.shape.\(tip.rawValue)")
    }

    private func colorOption(_ rgb: UInt32?, fill: Color, name: String) -> some View {
        let selected = draft.bookmarkColor == rgb
        return Button {
            draft.bookmarkColor = rgb
        } label: {
            Circle()
                .fill(fill)
                .frame(width: 30, height: 30)
                .overlay {
                    if rgb == nil {
                        Text("A").font(.caption.weight(.bold)).foregroundStyle(ReaderCustomTheme.color(draft.page))
                    }
                }
                .padding(3)
                .overlay { Circle().strokeBorder(selected ? palette.ink : .clear, lineWidth: 2) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) color")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader.custom.bookmark.color.\(rgb.map { String(format: "%06X", $0) } ?? "accent")")
    }
}

/// Draw the two read-along effects with the reader's own TextKit renderer.
struct ReaderCustomThemePreview: UIViewRepresentable {
    let palette: ReaderPalette
    let font: ReaderFont
    let scaledSize: CGFloat

    private let excerpt = "Every afternoon, the children played in the Giant’s garden. It was a large lovely garden, with soft green grass."

    func makeUIView(context: Context) -> HighlightableTextView.InnerTextView {
        let view = HighlightableTextView.InnerTextView()
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        return view
    }

    func updateUIView(_ view: HighlightableTextView.InnerTextView, context: Context) {
        let body = NSAttributedString(string: excerpt, attributes: [
            .font: font.uiFont(size: scaledSize),
            .foregroundColor: UIColor(palette.ink)
        ])
        let text = excerpt as NSString
        view.apply(body, backgrounds: [], activeWord: text.range(of: "garden", options: .backwards),
                   wordTint: palette.wordTint, wordInk: palette.wordInk,
                   sentence: text.range(of: "It was a large lovely garden, with soft green grass."),
                   sentenceColor: palette.sentenceUnderline)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: HighlightableTextView.InnerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.measureHeight(width: width))
    }
}

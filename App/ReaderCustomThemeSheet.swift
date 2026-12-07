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
                draft = ReaderCustomTheme(startingFrom: ReaderPalette(theme: theme, scheme: .light))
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
                .padding(16)
        }
        .background(palette.paper)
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

import SwiftUI

struct ReaderTypographySheet: View {
    var preferences: ReaderPreferences

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var inheritedScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sceneScheme: ColorScheme?
    @ScaledMetric(relativeTo: .caption2) private var themeCellWidth = 46.0
    @ScaledMetric(relativeTo: .body) private var fontPreviewSize = 17.0

    private var systemScheme: ColorScheme { sceneScheme ?? inheritedScheme }
    private var colors: ThemeSample { ThemeSample(preferences.theme, scheme: systemScheme) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("Theme") { themePicker }
                    group("Font") { fontPicker }
                    group("Size") { sizeSlider }
                    spacingAndMargins
                    group("Layout") { layoutToggles }
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .background(colors.paper)
            .foregroundStyle(colors.ink)
            .navigationTitle("Text Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(colors.paper, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(colors.isDark ? .dark : .light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .background { ReaderSystemAppearanceObserver { sceneScheme = $0 } }
        .environment(\.colorScheme, colors.isDark ? .dark : .light)
        .tint(colors.accent)
        .frame(idealWidth: 480, idealHeight: 640)
    }

    private var themePicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: themeCellWidth), spacing: 8)], spacing: 10) {
            ForEach(ReaderTheme.allCases) { theme in
                let sample = ThemeSample(theme, scheme: systemScheme)
                let selected = preferences.theme == theme

                Button {
                    preferences.theme = theme
                } label: {
                    VStack(spacing: 6) {
                        Text("Aa")
                            .font(.system(size: 18, design: .serif))
                            .foregroundStyle(sample.ink)
                            .frame(width: 42, height: 42)
                            .background(sample.paper, in: Circle())
                            .overlay { Circle().strokeBorder(colors.ink.opacity(0.2)) }
                            .padding(2)
                            .overlay { Circle().strokeBorder(colors.accent, lineWidth: selected ? 2 : 0) }
                        Text(theme.title)
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var fontPicker: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(ReaderFont.allCases) { font in
                let selected = preferences.font == font
                Button {
                    preferences.font = font
                } label: {
                    Text(font.title)
                        .font(Font(font.uiFont(size: fontPreviewSize)))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? colors.accent : colors.ink.opacity(0.2), lineWidth: selected ? 2 : 1)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var sizeSlider: some View {
        HStack(spacing: 12) {
            Text("A")
                .font(.subheadline)
                .accessibilityHidden(true)
            Slider(value: binding(\.size), in: ReaderPreferences.sizeRange, step: 1) {
                Text("Text size")
            }
            .accessibilityValue("\(preferences.size.formatted()) points")
            Text("A")
                .font(.title2)
                .accessibilityHidden(true)
            Text("\(preferences.size.formatted()) pt")
                .font(.caption.monospacedDigit())
                .accessibilityHidden(true)
        }
    }

    private var spacingAndMargins: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                lineSpacingPicker.frame(minWidth: 160)
                marginsPicker.frame(minWidth: 160)
            }
            VStack(alignment: .leading, spacing: 18) {
                lineSpacingPicker
                marginsPicker
            }
        }
    }

    @ViewBuilder
    private var lineSpacingPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            lineSpacingSelection.pickerStyle(.menu)
        } else {
            group("Line spacing") { lineSpacingSelection.pickerStyle(.segmented) }
        }
    }

    private var lineSpacingSelection: some View {
        Picker("Line spacing", selection: binding(\.lineSpacing)) {
            ForEach(ReaderPreferences.lineSpacingOptions, id: \.self) { option in
                Text(option.formatted(.number.precision(.fractionLength(1)))).tag(option)
            }
        }
    }

    @ViewBuilder
    private var marginsPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            marginsSelection.pickerStyle(.menu)
        } else {
            group("Margins") { marginsSelection.pickerStyle(.segmented) }
        }
    }

    private var marginsSelection: some View {
        Picker("Margins", selection: binding(\.margins)) {
            ForEach(ReaderMargins.allCases) { option in
                Text(option.title).tag(option)
            }
        }
    }

    private var layoutToggles: some View {
        VStack(spacing: 8) {
            Toggle("Justify and hyphenate", isOn: binding(\.justify))
            Divider()
            Toggle("Indent paragraphs", isOn: binding(\.indent))
            Divider()
            Toggle("Scroll instead of pages", isOn: binding(\.scroll))
            Divider()
            Toggle("Drop caps at chapter openings", isOn: binding(\.dropCap))
        }
    }

    private func group<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(colors.ink.opacity(0.75))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func binding<Value>(_ path: ReferenceWritableKeyPath<ReaderPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: path] }, set: { preferences[keyPath: path] = $0 })
    }
}

private struct ThemeSample {
    let paper: Color
    let ink: Color
    let accent: Color
    let isDark: Bool

    init(_ theme: ReaderTheme, scheme: ColorScheme) {
        let resolved = theme == .system ? (scheme == .dark ? ReaderTheme.dark : .paper) : theme
        isDark = resolved == .dark || resolved == .black
        switch resolved {
        case .paper, .system:
            (paper, ink, accent) = (Self.rgb(0xF4EFE6), Self.rgb(0x1F1A14), Self.rgb(0x8B5A2B))
        case .white:
            (paper, ink, accent) = (.white, Self.rgb(0x1A1A1A), Self.rgb(0x8B5A2B))
        case .sepia:
            (paper, ink, accent) = (Self.rgb(0xEADCC8), Self.rgb(0x2B2118), Self.rgb(0x7A4B22))
        case .dark:
            (paper, ink, accent) = (Self.rgb(0x141210), Self.rgb(0xE6DFD5), Self.rgb(0xD4A15A))
        case .black:
            (paper, ink, accent) = (.black, Self.rgb(0xDCD5CA), Self.rgb(0xD4A15A))
        }
    }

    private static func rgb(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

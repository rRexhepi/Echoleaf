import SwiftUI
import UIKit

struct ReaderTypographySheet: View {
    var preferences: ReaderPreferences

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var inheritedScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sceneScheme: ColorScheme?
    @State private var showCustomTheme = false
    @ScaledMetric(relativeTo: .caption) private var themeLabelSize = 12.0
    @ScaledMetric(relativeTo: .body) private var fontPreviewSize = 17.0

    private var systemScheme: ColorScheme { sceneScheme ?? inheritedScheme }
    private var colors: ReaderPalette { preferences.palette(scheme: systemScheme) }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            content
                .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        } else {
            content
        }
    }

    private var content: some View {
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
            .accessibilityIdentifier("reader.textSettings.scroll")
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
        .sheet(isPresented: $showCustomTheme) {
            ReaderCustomThemeSheet(
                draft: preferences.customTheme, font: preferences.font, scaledSize: preferences.scaledSize,
                onApply: preferences.applyCustomTheme
            )
            .environment(\.colorScheme, systemScheme)
            .tint(Theme.accent)
        }
        .environment(\.colorScheme, colors.isDark ? .dark : .light)
        .tint(colors.accent)
        .frame(idealWidth: 480, idealHeight: 640)
    }

    private var themePicker: some View {
        let font = UIFont.systemFont(ofSize: themeLabelSize)
        let widestWord = ReaderTheme.allCases
            .flatMap { $0.title.split(separator: " ") }
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        let minimum = max(75, ceil(widestWord) + 8)
        let columns = [GridItem(.adaptive(minimum: minimum), spacing: 8, alignment: .top)]
        let savedCustomTheme = preferences.savedCustomTheme
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(ReaderTheme.allCases) { theme in
                let isUnsetCustom = theme == .custom && savedCustomTheme == nil
                let sample = isUnsetCustom ? colors : ReaderPalette(
                    theme: theme, scheme: systemScheme, custom: savedCustomTheme ?? .defaultValue
                )
                let selected = preferences.theme == theme

                Button {
                    if theme == .custom {
                        showCustomTheme = true
                    } else {
                        preferences.theme = theme
                    }
                } label: {
                    VStack(spacing: 6) {
                        Group {
                            if isUnsetCustom {
                                Image(systemName: "paintpalette")
                                    .font(.system(size: 18))
                            } else {
                                Text("Aa")
                                    .font(.system(size: 18, design: .serif))
                            }
                        }
                        .foregroundStyle(sample.ink)
                        .frame(width: 42, height: 42)
                        .background(sample.paper, in: Circle())
                        .overlay { Circle().strokeBorder(colors.ink.opacity(0.2)) }
                        .padding(2)
                        .overlay { Circle().strokeBorder(colors.accent, lineWidth: selected ? 2 : 0) }
                        .accessibilityHidden(true)
                        Text(theme.title)
                            .font(.system(size: themeLabelSize))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("reader.theme.\(theme.rawValue)")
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
        let points = Double(preferences.scaledSize)
        let pointLabel = points.formatted(.number.precision(.fractionLength(0...1)))
        let accessibleValue: LocalizedStringKey = points == preferences.size
            ? "\(pointLabel) points"
            : "\(pointLabel) points with Dynamic Type"
        return HStack(spacing: 12) {
            Text("A")
                .font(.subheadline)
                .accessibilityHidden(true)
            Slider(value: binding(\.size), in: ReaderPreferences.sizeRange, step: 1) {
                Text("Text size")
            }
            .accessibilityValue(Text(accessibleValue))
            Text("A")
                .font(.title2)
                .accessibilityHidden(true)
            Text("\(pointLabel) pt")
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

import SwiftUI
import UIKit

private enum ReaderSettingsTab: String, CaseIterable, Identifiable {
    case themes, text, layout

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ReaderTypographySheet: View {
    static let compactDetent = PresentationDetent.custom(CompactHeight.self)

    private struct CompactHeight: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(context.maxDetentValue, max(360, context.maxDetentValue * 0.54))
        }
    }

    var preferences: ReaderPreferences
    @Binding var showCustomTheme: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.deviceColorScheme) private var deviceScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("inkandecho.reader.settingsTab") private var tab: ReaderSettingsTab = .themes
    @FocusState private var closeFocused: Bool
    @ScaledMetric(relativeTo: .caption) private var themeLabelSize = 11.0
    @ScaledMetric(relativeTo: .callout) private var fontPreviewSize = 15.0

    private var systemScheme: ColorScheme { deviceScheme ?? colorScheme }
    private var colors: ReaderPalette { preferences.palette(scheme: systemScheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 12)
                .padding(.top, 9)
            tabStrip
                .padding(.horizontal, 12)

            ScrollView {
                switch tab {
                case .themes: themes
                case .text: textSettings
                case .layout: layoutSettings
                }
            }
            .id(tab)
            .contentMargins(.horizontal, 12, for: .scrollContent)
            .contentMargins(.vertical, 8, for: .scrollContent)
            .accessibilityIdentifier("reader.textSettings.scroll")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(colors.paper)
        .readerAppearance(colors)
        .presentationBackground(colors.paper)
        .onAppear { closeFocused = true }
        .onKeyPress(.escape) {
            dismissLevel()
            return .handled
        }
        .accessibilityAction(.escape, dismissLevel)
        .sheet(isPresented: $showCustomTheme) {
            ReaderCustomThemeSheet(
                draft: preferences.customTheme, font: preferences.font, scaledSize: preferences.scaledSize,
                palette: colors, onApply: preferences.applyCustomTheme
            )
        }
    }

    private func dismissLevel() {
        if showCustomTheme {
            showCustomTheme = false
        } else {
            dismiss()
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                sizeStepper
                closeButton
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    title
                    Spacer(minLength: 4)
                    closeButton
                }
                sizeStepper
            }
        }
    }

    private var title: some View {
        Text("Reading settings")
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(colors.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .focused($closeFocused)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("reader.settings.close")
    }

    private var sizeStepper: some View {
        let label = preferences.size.formatted(.number.precision(.fractionLength(0...1)))
        return HStack(spacing: 0) {
            sizeButton("A−", increment: -1)
            colors.line.frame(width: 1)
                .accessibilityHidden(true)
            Text("\(label) pt")
                .font(.callout.monospacedDigit())
                .padding(.horizontal, 8)
                .frame(minWidth: 44)
                .accessibilityLabel("Text size")
                .accessibilityValue(Text("\(label) points"))
                .accessibilityIdentifier("reader.settings.size")
            colors.line.frame(width: 1)
                .accessibilityHidden(true)
            sizeButton("A+", increment: 1)
        }
        .fixedSize()
        .frame(minHeight: 44)
        .background(colors.chrome, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line) }
    }

    private func sizeButton(_ title: String, increment: Double) -> some View {
        let enabled = increment > 0
            ? preferences.size < ReaderPreferences.sizeRange.upperBound
            : preferences.size > ReaderPreferences.sizeRange.lowerBound
        return Button {
            preferences.size += increment
        } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(enabled ? colors.accent : colors.muted)
                .padding(.horizontal, 4)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(increment > 0 ? "Increase text size" : "Decrease text size")
        .accessibilityIdentifier(increment > 0 ? "reader.settings.size.increase" : "reader.settings.size.decrease")
    }

    private var tabStrip: some View {
        HStack(spacing: 0) {
            ForEach(ReaderSettingsTab.allCases) { item in
                let selected = item == tab
                Button {
                    tab = item
                } label: {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.60)
                        .foregroundStyle(selected ? colors.accent : colors.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(selected ? colors.accent : colors.line)
                                .frame(height: selected ? 2 : 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("reader.settings.tab.\(item.rawValue)")
            }
        }
    }

    private var themes: some View {
        let font = UIFont.systemFont(ofSize: themeLabelSize)
        let presets = ReaderTheme.allCases.filter { $0 != .custom }
        let widestWord = presets
            .flatMap { $0.title.split(separator: " ") }
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        let minimum = max(76, ceil(widestWord) + 12)
        return VStack(spacing: 6) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 6)], spacing: 4) {
                ForEach(presets) { preset in
                    presetTile(preset)
                }
            }
            rule
            customRow
        }
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
    }

    private func presetTile(_ preset: ReaderTheme) -> some View {
        let sample = ReaderPalette(theme: preset, scheme: systemScheme)
        let selected = preferences.theme == preset
        return Button {
            preferences.theme = preset
        } label: {
            VStack(spacing: 3) {
                themeSwatch(sample)
                Text(preset.title)
                    .font(.system(size: themeLabelSize))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? colors.chrome : .clear, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? colors.accent : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader.theme.\(preset.rawValue)")
    }

    private func themeSwatch(_ sample: ReaderPalette) -> some View {
        Text("Aa")
            .font(.system(size: 14, design: .serif))
            .foregroundStyle(sample.ink)
            .frame(width: 26, height: 26)
            .background(sample.paper, in: Circle())
            .overlay { Circle().strokeBorder(sample.line) }
            .accessibilityHidden(true)
    }

    private var customRow: some View {
        let saved = preferences.savedCustomTheme
        let selected = preferences.theme == .custom && saved != nil
        return HStack(spacing: 0) {
            Button {
                if saved == nil {
                    showCustomTheme = true
                } else {
                    preferences.theme = .custom
                }
            } label: {
                HStack(spacing: 8) {
                    if let saved {
                        themeSwatch(saved.palette)
                    } else {
                        Image(systemName: "paintpalette")
                            .font(.callout)
                            .foregroundStyle(colors.accent)
                            .frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                    }
                    Text("Custom")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Custom")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("reader.theme.custom")

            if saved != nil {
                Button {
                    showCustomTheme = true
                } label: {
                    Text("Edit")
                        .font(.subheadline)
                        .foregroundStyle(colors.accent)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit Custom theme")
                .accessibilityIdentifier("reader.theme.custom.edit")
            }
        }
        .background(selected ? colors.chrome : .clear, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? colors.accent : .clear)
        }
    }

    private var textSettings: some View {
        VStack(spacing: 10) {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(ReaderFont.allCases) { font in
                    fontCard(font)
                }
            }
            segmentedSetting(
                "Line spacing", id: "lineSpacing",
                values: ReaderPreferences.lineSpacingOptions, selection: binding(\.lineSpacing)
            ) {
                $0.formatted(.number.precision(.fractionLength(1)))
            }
        }
    }

    private func fontCard(_ font: ReaderFont) -> some View {
        let selected = preferences.font == font
        return Button {
            preferences.font = font
        } label: {
            HStack(spacing: 6) {
                Text("Aa")
                    .font(Font(font.uiFont(size: fontPreviewSize + 4)))
                    .accessibilityHidden(true)
                Text(font.title)
                    .font(Font(font.uiFont(size: fontPreviewSize)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? colors.chrome : .clear, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? colors.accent : colors.line)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(font.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader.settings.font.\(font.rawValue)")
    }

    private var layoutSettings: some View {
        VStack(spacing: 0) {
            segmentedSetting(
                "Margins", id: "margins",
                values: ReaderMargins.allCases, selection: binding(\.margins), label: \.title
            )
            rule
            layoutToggle("Justify and hyphenate", value: binding(\.justify), id: "justify")
            rule
            layoutToggle("Indent paragraphs", value: binding(\.indent), id: "indent")
            rule
            layoutToggle("Drop caps at chapter openings", value: binding(\.dropCap), id: "dropCap")
            rule
            layoutToggle("Scroll instead of pages", value: binding(\.scroll), id: "scroll")
            rule
            segmentedSetting(
                "Two pages", id: "twoPages",
                values: ReaderTwoPages.allCases, selection: binding(\.twoPages), label: \.rawValue
            )
        }
    }

    private func layoutToggle(_ title: String, value: Binding<Bool>, id: String) -> some View {
        Toggle(title, isOn: value)
            .font(.subheadline)
            .tint(colors.accent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("reader.settings.layout.\(id)")
    }

    private var rule: some View {
        colors.line.frame(height: 1).accessibilityHidden(true)
    }

    @ViewBuilder
    private func segmentedSetting<Value: Hashable>(
        _ title: String, id: String, values: [Value], selection: Binding<Value>, label: @escaping (Value) -> String
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { value in
                    Text(label(value)).tag(value)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .accessibilityIdentifier("reader.settings.\(id)")
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    settingLabel(title)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    segments(title, values: values, selection: selection, label: label)
                }
                VStack(alignment: .leading, spacing: 4) {
                    settingLabel(title)
                    segments(title, values: values, selection: selection, label: label)
                }
            }
        }
    }

    private func settingLabel(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func segments<Value: Hashable>(
        _ title: String, values: [Value], selection: Binding<Value>, label: @escaping (Value) -> String
    ) -> some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let selected = selection.wrappedValue == value
                Button {
                    selection.wrappedValue = value
                } label: {
                    Text(label(value))
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? colors.onAccent : colors.ink)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(selected ? colors.accent : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(colors.chrome, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func binding<Value>(_ path: ReferenceWritableKeyPath<ReaderPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: path] }, set: { preferences[keyPath: path] = $0 })
    }
}

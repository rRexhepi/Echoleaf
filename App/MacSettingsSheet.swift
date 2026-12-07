#if targetEnvironment(macCatalyst)
import SwiftUI

struct MacSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    let tipJar: TipJar

    var body: some View {
        VStack(spacing: 0) {
            SettingsView()
                .environment(tipJar)
            Divider()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .tint(theme.readerPalette?.accent)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .controlSize(.small)
        .frame(idealWidth: 780, idealHeight: 520)
        .appPresentationSurface(theme)
    }
}
#endif

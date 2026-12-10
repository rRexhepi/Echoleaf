import InkAndEchoCore
import SwiftUI
import UIKit

extension AppAppearancePreference {
    var label: String {
        switch self {
        case .readingTheme: "Match reading theme"
        case .light: "Light"
        case .dark: "Dark"
        case .matchDevice: "Match Device"
        }
    }
}

struct AppTheme {
    let readerPalette: ReaderPalette?

    init(readerPalette: ReaderPalette? = nil) {
        self.readerPalette = readerPalette
    }

    var canvas: Color { readerPalette?.paper ?? Theme.canvas }
    var canvasCool: Color { readerPalette?.chrome ?? Theme.canvasCool }
    var canvasDeep: Color { readerPalette?.chrome ?? Theme.canvasDeep }
    var ink: Color { readerPalette?.ink ?? Theme.ink }
    var inkSoft: Color { readerPalette?.ink ?? Theme.inkSoft }
    var inkMuted: Color { readerPalette?.muted ?? Theme.inkMuted }
    var hairline: Color { readerPalette?.line ?? Theme.hairline }
    var hairlineStrong: Color { readerPalette?.line ?? Theme.hairlineStrong }
    var accent: Color { readerPalette?.accent ?? Theme.accent }
    var onAccent: Color { readerPalette?.onAccent ?? Theme.onAccent }
    var warning: Color { readerPalette?.accent ?? Theme.warning }
    var primary: AnyShapeStyle { readerPalette.map { AnyShapeStyle($0.ink) } ?? AnyShapeStyle(.primary) }
    var secondary: AnyShapeStyle { readerPalette.map { AnyShapeStyle($0.muted) } ?? AnyShapeStyle(.secondary) }
}

extension EnvironmentValues {
    @Entry var appTheme = AppTheme()
    @Entry var deviceColorScheme: ColorScheme? = nil
}

struct AppAppearance<Content: View>: View {
    @AppStorage(AppAppearancePreference.storageKey) private var choice: AppAppearancePreference = .defaultValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var deviceScheme: ColorScheme?
    private var readerPreferences = ReaderPreferences()
    @ViewBuilder let content: () -> Content

    var body: some View {
        let readerPalette = choice == .readingTheme
            ? readerPreferences.palette(scheme: deviceScheme ?? colorScheme)
            : nil
        let appTheme = AppTheme(readerPalette: readerPalette)
        content()
            .tint(readerPalette?.accent)
            .environment(\.appTheme, appTheme)
            .environment(\.deviceColorScheme, deviceScheme)
            .background {
                AppWindowAppearance(
                    style: interfaceStyle(for: readerPalette),
                    tint: readerPalette.map { UIColor($0.accent) },
                    onChange: { deviceScheme = $0 }
                )
            }
    }

    private func interfaceStyle(for palette: ReaderPalette?) -> UIUserInterfaceStyle {
        switch choice {
        case .readingTheme: palette?.interfaceStyle ?? .unspecified
        case .light: .light
        case .dark: .dark
        case .matchDevice: .unspecified
        }
    }
}

/// Set the style on the app window and read the unforced traits from its scene.
/// UIKit uses the window's style for native presentations and its tint for
/// controls that inherit tint. System-owned panels draw their own surfaces.
private struct AppWindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    let tint: UIColor?
    let onChange: (ColorScheme) -> Void

    func makeUIView(context: Context) -> AppearanceView {
        let view = AppearanceView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AppearanceView, context: Context) {
        view.onChange = onChange
        guard view.style != style || view.tint != tint else { return }
        view.style = style
        view.tint = tint
        view.scheduleAppearanceUpdate()
    }

    final class AppearanceView: UIView {
        var onChange: ((ColorScheme) -> Void)?
        var style: UIUserInterfaceStyle = .unspecified
        var tint: UIColor?
        private weak var observedScene: UIWindowScene?
        private weak var styledWindow: UIWindow?
        private var registration: (any UITraitChangeRegistration)?
        private var appliedTint: UIColor?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let scene = window?.windowScene
            if observedScene !== scene {
                if let registration {
                    observedScene?.unregisterForTraitChanges(registration)
                }
                observedScene = scene
                registration = scene?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                    @MainActor @Sendable [weak self] (_: UIWindowScene, _: UITraitCollection) in
                    self?.publishDeviceScheme()
                }
            }
            scheduleAppearanceUpdate()
        }

        func scheduleAppearanceUpdate() {
            // Changing the window can reenter UIKit layout. Defer until the
            // current SwiftUI update or UIKit insertion has finished.
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                publishDeviceScheme()
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
                if styledWindow !== window || appliedTint != tint {
                    styledWindow = window
                    appliedTint = tint
                    window.tintColor = tint
                }
            }
        }

        private func publishDeviceScheme() {
            switch observedScene?.traitCollection.userInterfaceStyle {
            case .dark: onChange?(.dark)
            case .light: onChange?(.light)
            default: break
            }
        }
    }
}

extension View {
    func appListSurface(_ theme: AppTheme) -> some View {
        scrollContentBackground(theme.readerPalette == nil ? .automatic : .hidden)
            .background { theme.readerPalette?.paper.ignoresSafeArea() }
            .foregroundStyle(theme.primary)
    }

    func appListRows(_ theme: AppTheme, selected: Bool = false) -> some View {
        listRowBackground(selected ? theme.readerPalette?.accent : theme.readerPalette?.chrome)
            .listRowSeparatorTint(theme.readerPalette?.line)
            .listSectionSeparatorTint(theme.readerPalette?.line)
    }

    func appNavigationBar(_ theme: AppTheme, backgroundVisibility: Visibility = .visible) -> some View {
        background {
            if let palette = theme.readerPalette {
                Color.clear
                    .toolbarBackground(palette.paper, for: .navigationBar)
                    .toolbarBackground(backgroundVisibility, for: .navigationBar)
                    .toolbarColorScheme(palette.colorScheme, for: .navigationBar)
            }
        }
    }

    func appPresentationSurface(_ theme: AppTheme) -> some View {
        background {
            if let palette = theme.readerPalette {
                palette.paper.ignoresSafeArea()
                    .presentationBackground(palette.paper)
            }
        }
    }
}

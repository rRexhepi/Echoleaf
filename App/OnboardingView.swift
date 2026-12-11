#if os(iOS)
import SwiftUI

/// The welcome tour shown on first launch and replayed from Settings.
struct OnboardingView: View {
    enum Mode {
        case firstRun(onImport: () -> Void, onTryDemo: () -> Void)
        case replay(onDone: () -> Void)

        var finish: () -> Void {
            switch self {
            case let .firstRun(onImport, _): onImport
            case let .replay(onDone): onDone
            }
        }

        var tryDemo: (() -> Void)? {
            if case let .firstRun(_, action) = self { return action }
            return nil
        }

        var closeReplay: (() -> Void)? {
            if case let .replay(onDone) = self { return onDone }
            return nil
        }

        var finishTitle: LocalizedStringKey {
            closeReplay == nil ? "Import a book" : "Done"
        }
    }

    @Environment(\.appTheme) private var theme
    let mode: Mode
    @State private var page: Int = 0

    private let totalPages = 4

    var body: some View {
        GeometryReader { geometry in
            let division = SurfaceDivisionLayout(geometry: geometry)
            let layout = division.map { AnyLayout($0) } ?? AnyLayout(VStackLayout(spacing: 0))
            layout {
                TabView(selection: $page) {
                    onboardingPage(welcome).tag(0)
                    onboardingPage(howItWorks).tag(1)
                    onboardingPage(privacy).tag(2)
                    onboardingPage(ready).tag(3)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                footer
            }
        }
        .background(theme.canvas.ignoresSafeArea())
        .appPresentationSurface(theme)
        .ignoresSafeArea(.keyboard)
    }

    // MARK: - Screens

    private func onboardingPage<Content: View>(_ content: Content) -> some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .frame(maxWidth: 540, minHeight: geometry.size.height)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 32) {
            Spacer()
            logomark
            VStack(spacing: 12) {
                Text("Echoleaf")
                    .font(.system(size: 32, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.ink)
                Text("Listen to an audiobook, read its ebook, or follow the text as you listen.")
                    .font(.system(size: 16, design: .serif))
                    .foregroundStyle(theme.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
        }
    }

    private var howItWorks: some View {
        VStack(spacing: 24) {
            Spacer()
            VStack(spacing: 6) {
                Text("How it works")
                    .font(.system(size: 24, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.ink)
            }
            VStack(spacing: 14) {
                onboardingCell(n: 1, title: "Attach", body: "Import an ebook, then open it and attach its audiobook.")
                onboardingCell(n: 2, title: "Align", body: "Sync the audio to the text on this device. Choose Normal, Fast, Light or Light and fast in Settings.")
                onboardingCell(n: 3, title: "Read along", body: readAlongHint)
            }
            .padding(.horizontal, 24)
            Spacer()
        }
    }

    private var readAlongHint: String {
        #if targetEnvironment(macCatalyst)
        "With Read-along on in the player, the page follows the narrator. Choose Play from Here in a paragraph’s ⋯ menu."
        #else
        "With Read-along on in the player, the page follows the narrator. Press and hold a paragraph, then choose Play from Here."
        #endif
    }

    private var privacy: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("Local first")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.5)
                .textCase(.uppercase)
                .foregroundStyle(theme.accent)
            Text("Audio syncing happens on this device.")
                .font(.system(size: 24, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Text("Echoleaf transcribes your audiobook and matches it to your ebook locally. Your notes are saved on this device.")
                .font(.system(size: 15, design: .serif))
                .foregroundStyle(theme.inkSoft)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                privacyLine("no account")
                privacyLine("no analytics")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.canvasCool)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(theme.hairline, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 32)
            .padding(.top, 12)
            Spacer()
        }
    }

    private var ready: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("You're set.")
                .font(.system(size: 32, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(theme.ink)
            if let tryDemo = mode.tryDemo {
                Text("Start with an ebook, or try the demo to see how a synced audiobook follows the text.")
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(theme.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button(action: tryDemo) {
                    Text("Try it with a demo book")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(theme.accent)
                        .clipShape(Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                Text("a ten-minute story, narration already synced")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.inkMuted)
            }
            Spacer()
        }
    }

    // MARK: - Pieces

    private var logomark: some View {
        Image(decorative: "InkAndEchoMark")
            .resizable()
            .scaledToFill()
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .stroke(theme.hairlineStrong, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 6)
    }

    private func onboardingCell(n: Int, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)")
                .font(.system(size: 14, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(theme.onAccent)
                .frame(width: 28, height: 28)
                .background(theme.accent)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.ink)
                Text(body)
                    .font(.system(size: 13, design: .serif))
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.canvasCool)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(theme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func privacyLine(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accent)
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.inkSoft)
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                pageIndicator
                Spacer(minLength: 8)
                footerButtons
            }
            VStack(spacing: 8) {
                pageIndicator
                footerButtons
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .background(theme.canvasCool)
        .overlay(Rectangle().fill(theme.hairline).frame(height: 1), alignment: .top)
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<totalPages, id: \.self) { idx in
                Circle()
                    .fill(idx == page ? theme.accent : theme.hairlineStrong)
                    .frame(width: 6, height: 6)
            }
        }
    }

    private var footerButtons: some View {
        HStack(spacing: 8) {
            if page < totalPages - 1, let close = mode.closeReplay {
                secondaryFooterButton("Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            if page > 0 {
                secondaryFooterButton("Back") {
                    withAnimation { page -= 1 }
                }
            }
            Button {
                if page < totalPages - 1 {
                    withAnimation { page += 1 }
                } else {
                    mode.finish()
                }
            } label: {
                Text(page < totalPages - 1 ? "Continue" : mode.finishTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(theme.accent)
                    .clipShape(Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(page == totalPages - 1 && mode.closeReplay != nil ? .cancelAction : nil)
        }
    }

    private func secondaryFooterButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.inkSoft)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.canvasCool)
                .overlay(Capsule().stroke(theme.hairline, lineWidth: 1))
                .clipShape(Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif

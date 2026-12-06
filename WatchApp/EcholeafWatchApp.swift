import SwiftUI
import UIKit

@main
struct EcholeafWatchApp: App {
    @State private var remote = WatchRemoteConnection()

    var body: some Scene {
        WindowGroup {
            WatchRemoteView(remote: remote)
        }
    }
}

private let watchAccent = Color(red: 0.79, green: 0.60, blue: 0.42)

private struct WatchRemoteView: View {
    private enum Page { case nowPlaying, readAlong, library }

    let remote: WatchRemoteConnection
    @Environment(\.scenePhase) private var scenePhase
    @State private var page: Page = .nowPlaying

    var body: some View {
        Group {
            switch remote.status {
            case .connecting:
                ProgressView("Connecting to iPhone…")
            case .disconnected:
                WatchMessage(
                    title: "iPhone Out of Reach", icon: "iphone.slash",
                    detail: "Keep your paired iPhone nearby to control playback."
                )
            case .incompatible:
                WatchMessage(
                    title: "Update Echoleaf", icon: "arrow.down.circle",
                    detail: "Update Echoleaf on your iPhone and Apple Watch to reconnect."
                )
            case .connected, .stale:
                TabView(selection: $page) {
                    nowPlaying.tag(Page.nowPlaying)
                    WatchReadAlongPage(playback: remote.playback).tag(Page.readAlong)
                    watchLibrary.tag(Page.library)
                }
                .tabViewStyle(.page)
                .overlay(alignment: .top) {
                    if remote.status == .stale {
                        Text("Updating from iPhone…")
                            .font(.caption2)
                            .padding(4)
                            .background(.regularMaterial, in: Capsule())
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .tint(watchAccent)
        .task(id: scenePhase == .active ? page : nil) {
            guard scenePhase == .active else { return }
            let libraryVisible = page == .library
            while !Task.isCancelled {
                remote.refresh(includeLibrary: libraryVisible)
                let delay = !libraryVisible && remote.playback?.isPlaying == true ? 750 : 2_000
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
        .alert("iPhone Playback", isPresented: Binding(
            get: { remote.commandError != nil },
            set: { if !$0 { remote.commandError = nil } }
        )) {
            Button("OK") { remote.commandError = nil }
        } message: {
            Text(remote.commandError ?? "")
        }
    }

    @ViewBuilder
    private var nowPlaying: some View {
        if let playback = remote.playback {
            WatchNowPlaying(playback: playback, artwork: remote.artwork, disabled: remote.controlsDisabled) { action in
                remote.perform(.transport(bookID: playback.book.id, action: action))
            }
        } else {
            VStack(spacing: 8) {
                WatchMessage(title: "Nothing Playing", icon: "headphones", detail: "Start an audiobook on iPhone or from Library.")
                Button("Open Library") { page = .library }
                    .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private var watchLibrary: some View {
        if remote.libraryFailed {
            WatchMessage(title: "Library Unavailable", icon: "books.vertical",
                         detail: "Echoleaf couldn’t load your audiobooks from iPhone.")
        } else if let library = remote.library {
            if library.isEmpty {
                WatchMessage(title: "No Audiobooks", icon: "books.vertical", detail: "Attach an audiobook in Echoleaf on iPhone.")
            } else {
                List {
                    Section("Recent Audiobooks") {
                        ForEach(library) { book in
                            Button {
                                remote.perform(.startBook(book.id)) { page = .nowPlaying }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(book.title).lineLimit(2)
                                        if !book.author.isEmpty {
                                            Text(book.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 2)
                                    Image(systemName: "play.fill")
                                        .font(.caption)
                                        .foregroundStyle(watchAccent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityHint("Play on iPhone")
                            .disabled(remote.controlsDisabled)
                        }
                    }
                }
            }
        } else {
            ProgressView("Loading Library…")
        }
    }
}

private struct WatchNowPlaying: View {
    private enum Control: String, Identifiable {
        case speed, sleep
        var id: Self { self }
    }

    let playback: WatchPlayback
    let artwork: Data?
    let disabled: Bool
    let perform: (WatchTransport) -> Void
    @State private var control: Control?

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    cover
                        .frame(width: 43, height: 52)
                        .clipShape(.rect(cornerRadius: 5))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(playback.book.title)
                            .font(.headline)
                            .lineLimit(2)
                        if let chapter = playback.chapter {
                            Text(chapter).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        } else if !playback.book.author.isEmpty {
                            Text(playback.book.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                VStack(spacing: 3) {
                    ProgressView(value: playback.progress)
                        .accessibilityLabel("Playback progress")
                    HStack {
                        Text(timeString(playback.position))
                        Spacer()
                        Text(timeString(playback.duration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
                HStack(spacing: 7) {
                    transport(.skipBack, icon: "gobackward.\(AudiobookControls.skipSeconds)",
                              label: "Back \(AudiobookControls.skipSeconds) seconds")
                    transport(playback.isPlaying ? .pause : .play,
                              icon: playback.isPlaying ? "pause.fill" : "play.fill",
                              label: playback.isPlaying ? "Pause" : "Play", primary: true)
                    transport(.skipForward, icon: "goforward.\(AudiobookControls.skipSeconds)",
                              label: "Forward \(AudiobookControls.skipSeconds) seconds")
                }
                HStack(spacing: 7) {
                    Button(rateString(playback.rate)) { control = .speed }
                        .accessibilityLabel("Speed, \(rateString(playback.rate))")
                    Button(sleepLabel) { control = .sleep }
                        .accessibilityLabel("Sleep timer, \(sleepLabel)")
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .disabled(disabled)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
        .sheet(item: $control) { selection in
            NavigationStack {
                List {
                    switch selection {
                    case .speed:
                        ForEach(AudiobookControls.rates, id: \.self) { rate in
                            option(rateString(rate), active: rate == playback.rate, action: .rate(rate))
                        }
                    case .sleep:
                        option("Off", active: playback.sleepRemaining == nil, action: .cancelSleep)
                        ForEach(AudiobookControls.sleepMinutes, id: \.self) { minutes in
                            option("\(minutes) minutes", active: false, action: .sleepMinutes(minutes))
                        }
                        if playback.canSleepAtChapterEnd {
                            option("End of chapter", active: playback.sleepAtChapterEnd, action: .sleepEndOfChapter)
                        }
                    }
                }
                .navigationTitle(selection == .speed ? "Speed" : "Sleep Timer")
            }
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let artwork, let image = UIImage(data: artwork) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            RoundedRectangle(cornerRadius: 5)
                .fill(watchAccent.opacity(0.18))
                .overlay { Image(systemName: "book.closed.fill").foregroundStyle(watchAccent) }
        }
    }

    private var sleepLabel: String {
        if playback.sleepAtChapterEnd { return "Chapter end" }
        guard let remaining = playback.sleepRemaining, remaining.isFinite else { return "Sleep" }
        return "\(max(1, Int(ceil(remaining / 60)))) min"
    }

    private func transport(_ action: WatchTransport, icon: String, label: String, primary: Bool = false) -> some View {
        Button {
            perform(action)
        } label: {
            Image(systemName: icon)
                .font(primary ? .title3 : .body)
                .frame(maxWidth: .infinity, minHeight: 33)
                .background(primary ? watchAccent : Color.white.opacity(0.14), in: Capsule())
                .foregroundStyle(primary ? Color.black : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .disabled(disabled)
    }

    private func option(_ title: String, active: Bool, action: WatchTransport) -> some View {
        Button {
            perform(action)
            control = nil
        } label: {
            HStack {
                Text(title)
                Spacer()
                if active { Image(systemName: "checkmark").foregroundStyle(watchAccent) }
            }
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(disabled)
    }

    private func rateString(_ rate: Float) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}

private struct WatchReadAlongPage: View {
    let playback: WatchPlayback?

    var body: some View {
        switch playback?.readAlong {
        case .sentence(let sentence):
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Read-along")
                            .font(.caption)
                            .foregroundStyle(watchAccent)
                            .id("heading")
                        Text(sentence)
                            .font(.system(.title3, design: .serif))
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 12)
                }
                .onChange(of: sentence) { scroll.scrollTo("heading", anchor: .top) }
            }
        case .sentenceModeRequired:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "On iPhone, open Settings → Read-along and choose Sentence.")
        case .alignmentRequired:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Align this audiobook in Echoleaf on iPhone.")
        case .preparing:
            ProgressView("Loading Read-along…")
        case .waitingForNarration:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Sentences appear when the narration starts.")
        case nil:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Start an aligned audiobook on iPhone.")
        }
    }
}

private struct WatchMessage: View {
    let title: String
    let icon: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3).foregroundStyle(watchAccent).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 7)
    }
}

private func timeString(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "–:––" }
    let total = Int(seconds)
    let hours = total / 3_600
    let minutes = total / 60 % 60
    let secondsPart = total % 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secondsPart) }
    return String(format: "%d:%02d", minutes, secondsPart)
}

import SwiftUI
import UIKit
import WatchKit

@main
struct EcholeafWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApplicationDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchRemoteView(remote: .shared)
        }
    }
}

private let watchAccent = Color(red: 0.79, green: 0.60, blue: 0.42)

private struct WatchRemoteView: View {
    private enum Page { case nowPlaying, readAlong, library, settings }

    let remote: WatchRemoteConnection
    @Environment(\.scenePhase) private var scenePhase
    @State private var page: Page = .nowPlaying
    @State private var selectedBook: WatchBookSummary?
    @State private var removeDownload: WatchInstalledDownload?

    var body: some View {
        TabView(selection: $page) {
            nowPlaying.tag(Page.nowPlaying)
            WatchReadAlongPage(
                playback: remote.player.playback ?? visiblePhonePlayback, onWatch: remote.player.download != nil
            ).tag(Page.readAlong)
            watchLibrary.tag(Page.library)
            WatchSettingsPage(remote: remote).tag(Page.settings)
        }
        .tabViewStyle(.page)
        .tint(watchAccent)
        .task(id: scenePhase == .active ? page : nil) {
            guard scenePhase == .active else { return }
            remote.player.expirePausedSleepTimer()
            let libraryVisible = page == .library
            while !Task.isCancelled {
                remote.refresh(includeLibrary: libraryVisible)
                let delay = !libraryVisible && remote.player.download == nil && remote.playback?.isPlaying == true ? 750 : 2_000
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { remote.requireFreshSettings() }
            else { remote.player.checkpoint() }
        }
        .sheet(item: $selectedBook) { book in
            phoneBookActions(book)
        }
        .confirmationDialog("Remove from Apple Watch?", isPresented: Binding(
            get: { removeDownload != nil },
            set: { if !$0 { removeDownload = nil } }
        ), titleVisibility: .visible, presenting: removeDownload) { download in
            Button("Remove Download", role: .destructive) { remote.downloads.remove(download) }
        } message: { download in
            Text(download.manifest.book.title)
        }
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { dismissAlert() } }
        )) {
            Button("OK") { dismissAlert() }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var alertTitle: String {
        if remote.player.errorMessage != nil { return "Apple Watch Playback" }
        if remote.downloads.errorMessage != nil { return "Watch Downloads" }
        if remote.iCloudSyncError != nil { return "iCloud Sync on iPhone" }
        return "iPhone Playback"
    }

    private var alertMessage: String? {
        remote.player.errorMessage ?? remote.downloads.errorMessage ?? remote.iCloudSyncError ?? remote.commandError
    }

    private func dismissAlert() {
        remote.player.errorMessage = nil
        remote.downloads.errorMessage = nil
        remote.iCloudSyncError = nil
        remote.commandError = nil
    }

    private var visiblePhonePlayback: WatchPlayback? {
        remote.status == .connected || remote.status == .stale ? remote.playback : nil
    }

    @ViewBuilder
    private var nowPlaying: some View {
        if let playback = remote.player.playback, let download = remote.player.download {
            WatchNowPlaying(
                playback: playback, artwork: download.manifest.artwork, source: "Apple Watch",
                disabled: false, playingIntent: remote.player.wantsPlayback,
                choosingAudioOutput: remote.player.choosingAudioOutput, chapters: download.manifest.chapters,
                perform: remote.player.perform, selectChapter: remote.player.seekToChapter
            )
        } else if let playback = visiblePhonePlayback {
            WatchNowPlaying(
                playback: playback, artwork: remote.artwork,
                source: remote.status == .stale ? "Updating from iPhone…" : "iPhone",
                disabled: remote.controlsDisabled,
                perform: { remote.perform(.transport(bookID: playback.book.id, action: $0)) }
            )
        } else {
            VStack(spacing: 8) {
                switch remote.status {
                case .connecting: ProgressView("Connecting to iPhone…")
                case .disconnected:
                    WatchMessage(title: "Can’t Reach iPhone", icon: "iphone.slash",
                                 detail: "Play a download from Library.")
                case .incompatible:
                    WatchMessage(title: "Update Echoleaf", icon: "arrow.down.circle",
                                 detail: "Update Echoleaf on your iPhone and Apple Watch to reconnect.")
                case .connected, .stale:
                    WatchMessage(title: "Nothing Playing", icon: "headphones",
                                 detail: "Choose an audiobook from Library.")
                }
                Button("Open Library") { page = .library }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var watchLibrary: some View {
        List {
            Section("Downloaded") {
                if remote.downloads.books.isEmpty {
                    Text("No downloads").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(remote.downloads.books, id: \.manifest.transferID) { download in
                    Button {
                        remote.playDownload(download)
                        page = .nowPlaying
                    } label: {
                        bookRow(
                            download.manifest.book.title,
                            detail: downloadSize(download), icon: "play.fill"
                        )
                    }
                    .accessibilityHint("Play on Apple Watch")
                    .swipeActions {
                        Button(role: .destructive) { removeDownload = download } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                    .accessibilityAction(named: "Remove Download") { removeDownload = download }
                }
            }
            transferSection
            Section("On iPhone") {
                phoneBooks
            }
        }
    }

    @ViewBuilder
    private var phoneBooks: some View {
        if remote.status == .disconnected {
            Text("iPhone out of reach").font(.footnote).foregroundStyle(.secondary)
        } else if remote.status == .incompatible {
            Text("Update Echoleaf to reconnect").font(.footnote).foregroundStyle(.secondary)
        } else if remote.libraryFailed {
            Text("Library unavailable").font(.footnote).foregroundStyle(.secondary)
        } else if let library = remote.library {
            if library.isEmpty {
                Text("Attach an audiobook in Echoleaf on iPhone.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(library) { book in
                Button { selectedBook = book } label: {
                    bookRow(book.title, detail: book.author, icon: "chevron.right")
                }
                .disabled(remote.controlsDisabled)
            }
        } else {
            ProgressView("Loading Library…")
        }
    }

    @ViewBuilder
    private var transferSection: some View {
        let transfers = remote.downloads.transfers.filter {
            !$0.phase.isTerminal || $0.phase == .failed || $0.phase == .sourceChanged
        }
        let preparing = (remote.library ?? []).filter { remote.preparing[$0.id] != nil }
        if !transfers.isEmpty || !preparing.isEmpty {
            Section("Transfers") {
                ForEach(preparing) { book in
                    if let id = remote.preparing[book.id] {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(book.title).lineLimit(2)
                            ProgressView("Waiting for iPhone…").font(.caption2)
                            cancelButton(bookID: book.id, transferID: id, digest: nil)
                        }
                    }
                }
                ForEach(transfers) { transfer in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(transfer.book.title).lineLimit(2)
                        switch transfer.phase {
                        case .failed:
                            if transfer.problem == .openIPhone {
                                Text("Open Echoleaf on iPhone to retry.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            } else {
                                Text("Download failed").font(.caption2).foregroundStyle(.secondary)
                                retryDownload(transfer.book, title: "Try Again")
                            }
                        case .sourceChanged:
                            Text("Audiobook changed on iPhone.").font(.caption2).foregroundStyle(.secondary)
                            retryDownload(transfer.book, title: "Send Updated Copy")
                        case .preparing, .transferring, .installing:
                            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                                let progress = remote.downloads.installProgress(for: transfer)
                                ProgressView(value: progress) {
                                    Text(transferLabel(transfer.phase)).font(.caption2)
                                }
                            }
                            cancelButton(bookID: transfer.book.id, transferID: transfer.id, digest: transfer.audio?.sourceDigest)
                        case .installed, .cancelled, .removed:
                            EmptyView()
                        }
                    }
                }
            }
        }
    }

    private func retryDownload(_ book: WatchBookSummary, title: String) -> some View {
        Button(title) { remote.sendToWatch(book) }
            .disabled(remote.controlsDisabled || remote.preparing[book.id] != nil)
            .font(.caption2)
    }

    private func cancelButton(bookID: UUID, transferID: UUID, digest: String?) -> some View {
        Button("Cancel", role: .destructive) {
            remote.cancelDownload(bookID: bookID, transferID: transferID, digest: digest)
        }
        .font(.caption2)
    }

    private func phoneBookActions(_ book: WatchBookSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(book.title).font(.headline)
                Button {
                    remote.player.checkpoint()
                    remote.perform(.startBook(book.id)) {
                        remote.usePhone()
                        page = .nowPlaying
                    }
                    selectedBook = nil
                } label: { Label("Play on iPhone", systemImage: "iphone") }
                Button {
                    remote.sendToWatch(book)
                    selectedBook = nil
                } label: { Label("Send to Watch", systemImage: "applewatch.and.arrow.forward") }
                .disabled(remote.preparing[book.id] != nil ||
                          remote.downloads.transfers.contains { $0.book.id == book.id && !$0.phase.isTerminal })
            }
            .disabled(remote.controlsDisabled)
            .padding(.horizontal, 6)
        }
    }

    private func bookRow(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Image(systemName: icon).font(.caption).foregroundStyle(watchAccent).accessibilityHidden(true)
        }
    }

    private func downloadSize(_ download: WatchInstalledDownload) -> String {
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        let contents = try? FileManager.default.contentsOfDirectory(at: download.directoryURL, includingPropertiesForKeys: Array(keys))
        let sizes = contents?.compactMap { try? $0.resourceValues(forKeys: keys).fileSize }
        let bytes = max(download.manifest.audioByteCount, sizes?.reduce(0) { $0 + Int64($1) } ?? 0)
        return bytes.formatted(.byteCount(style: .file))
    }

    private func transferLabel(_ phase: WatchTransferPhase) -> String {
        switch phase {
        case .preparing: "Preparing on iPhone"
        case .transferring: "Sending to Watch"
        case .installing: "Installing"
        case .installed: "Downloaded"
        case .failed: "Download failed"
        case .cancelled: "Cancelled"
        case .removed: "Removed"
        case .sourceChanged: "Audiobook changed"
        }
    }
}

private struct WatchSettingsPage: View {
    let remote: WatchRemoteConnection
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmingEnable = false

    var body: some View {
        List {
            Section {
                switch remote.status {
                case .connecting, .stale:
                    ProgressView("Checking iPhone…")
                case .disconnected:
                    Text("Reconnect your iPhone to check or change iCloud Sync.")
                case .incompatible:
                    Text("Update Echoleaf on your iPhone and Apple Watch.")
                case .connected:
                    if remote.requestedICloudSync != nil {
                        ProgressView("Updating iPhone…")
                    } else if remote.checkingSettings {
                        ProgressView("Checking iPhone…")
                    } else if let setting = remote.iCloudSync {
                        Toggle("iCloud Sync on iPhone", isOn: Binding(
                            get: { setting.isEnabled },
                            set: { enabled in
                                if enabled { confirmingEnable = true }
                                else { remote.setICloudSync(false) }
                            }
                        ))
                        .disabled(remote.controlsDisabled || scenePhase != .active)
                    } else {
                        Text("Can’t check iCloud Sync. Try again or check Echoleaf on your iPhone.")
                    }
                }
            } header: {
                Text("Settings")
            } footer: {
                Text("Your paired iPhone can back up and sync your Echoleaf library with iCloud, including listening progress from this watch.")
            }
        }
        .confirmationDialog("Turn on iCloud Sync on iPhone?", isPresented: $confirmingEnable, titleVisibility: .visible) {
            Button("Turn On") { remote.setICloudSync(true) }
        } message: {
            Text("Your iPhone will back up and sync your Echoleaf library with iCloud.")
        }
        .onChange(of: scenePhase) { confirmingEnable = false }
        .onChange(of: remote.status) { confirmingEnable = false }
        .onChange(of: remote.iCloudSync?.isEnabled) { confirmingEnable = false }
    }
}

private struct WatchNowPlaying: View {
    private enum Control: String, Identifiable {
        case speed, sleep, chapters
        var id: Self { self }

        var title: String {
            switch self {
            case .speed: "Speed"
            case .sleep: "Sleep Timer"
            case .chapters: "Chapters"
            }
        }
    }

    let playback: WatchPlayback
    let artwork: Data?
    let source: String
    let disabled: Bool
    let playingIntent: Bool?
    let choosingAudioOutput: Bool
    let chapters: [WatchDownloadChapter]
    let perform: (WatchTransport) -> Void
    let selectChapter: ((WatchDownloadChapter) -> Void)?
    @State private var control: Control?

    init(
        playback: WatchPlayback, artwork: Data?, source: String, disabled: Bool, playingIntent: Bool? = nil,
        choosingAudioOutput: Bool = false, chapters: [WatchDownloadChapter] = [],
        perform: @escaping (WatchTransport) -> Void, selectChapter: ((WatchDownloadChapter) -> Void)? = nil
    ) {
        self.playback = playback
        self.artwork = artwork
        self.source = source
        self.disabled = disabled
        self.playingIntent = playingIntent
        self.choosingAudioOutput = choosingAudioOutput
        self.chapters = chapters
        self.perform = perform
        self.selectChapter = selectChapter
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 7) {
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
                            if chapters.isEmpty {
                                Text(chapter).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            } else {
                                Button { control = .chapters } label: {
                                    HStack(spacing: 3) {
                                        Text(chapter).lineLimit(1)
                                        Image(systemName: "chevron.right")
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Choose a chapter")
                            }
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
                    let active = playingIntent ?? playback.isPlaying
                    transport(.skipBack, icon: "gobackward.\(AudiobookControls.skipSeconds)",
                              label: "Back \(AudiobookControls.skipSeconds) seconds")
                    transport(active ? .pause : .play, icon: active ? "pause.fill" : "play.fill",
                              label: active ? "Pause" : "Play", primary: true)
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
                Text(choosingAudioOutput ? "Connecting to audio output…" : source)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
        // Scrolled content stops below the clock. It still runs to the bottom edge.
        .mask { Rectangle().ignoresSafeArea(edges: .bottom) }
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
                    case .chapters:
                        ForEach(chapters, id: \.start) { chapter in
                            Button {
                                selectChapter?(chapter)
                                control = nil
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(chapter.title)
                                    Text(timeString(chapter.start)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(selection.title)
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
    let onWatch: Bool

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
            WatchMessage(
                title: "Read-along", icon: "text.quote",
                detail: onWatch ? "Choose Sentence in iPhone Read-along settings, then reconnect." :
                    "On iPhone, open Settings → Read-along and choose Sentence."
            )
        case .alignmentRequired:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Align this audiobook in Echoleaf on iPhone.")
        case .preparing:
            ProgressView("Loading Read-along…")
        case .waitingForNarration:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Sentences appear when the narration starts.")
        case nil:
            WatchMessage(title: "Read-along", icon: "text.quote", detail: "Start an aligned audiobook to follow the narration.")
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
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

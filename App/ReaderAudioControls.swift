#if os(iOS)
import SwiftUI
import InkAndEchoCore

struct ReaderFloatingAudioControls: View {
    @ScaledMetric(relativeTo: .body) private var playSize: CGFloat = 34

    let bookID: UUID
    let palette: ReaderPalette
    let isVisible: Bool
    let onExpand: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            ReaderTransport(bookID: bookID, palette: palette, playSize: playSize, spacing: 0, compact: true)
            Color.clear.frame(width: 54, height: 44)
                .overlay {
                    if isVisible {
                        ReaderAudioScrubber(bookID: bookID, palette: palette, compact: true)
                    }
                }
            Button(action: onExpand) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .readerButtonStyle(ink: palette.ink)
            .accessibilityLabel("Show audio controls")
            .help("Show audio controls")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(palette.chrome, in: Capsule())
        .background(palette.paper, in: Capsule())
        .overlay { Capsule().strokeBorder(palette.line, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .padding(.vertical, 6)
        .opacity(isVisible ? 1 : 0)
        .readerAudioAccessibilityHidden(!isVisible)
        .allowsHitTesting(isVisible)
    }
}

extension View {
    func readerAudioAccessibilityHidden(_ hidden: Bool) -> some View {
        modifier(ReaderAudioAccessibilityVisibility(hidden: hidden))
    }
}

private struct ReaderAudioAccessibilityVisibility: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        // Only the accessibility representation changes identity.
        content.accessibilityRepresentation {
            if hidden {
                EmptyView()
            } else {
                content
            }
        }
    }
}

struct ReaderSwitchToAudiobookBar: View {
    @ScaledMetric(relativeTo: .subheadline) private var scaledTitleSize: CGFloat = 14

    let palette: ReaderPalette
    let loadedTitle: String
    let immersive: Bool
    let onSwitch: () -> Void

    var body: some View {
        Button(action: onSwitch) {
            HStack(spacing: 10) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play this audiobook")
                        .font(.system(size: immersive ? scaledTitleSize : 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(immersive ? 1 : nil)
                    Text("“\(loadedTitle)” is playing")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .readerAudioChrome(palette)
            .contentShape(Rectangle())
        }
        .readerButtonStyle(ink: palette.ink)
        .accessibilityLabel("Play this audiobook")
        .accessibilityValue("“\(loadedTitle)” is playing")
    }
}

struct ReaderAudioPanel: View {
    @Environment(AudioCoordinator.self) private var audio

    let bookID: UUID
    let palette: ReaderPalette
    let compact: Bool
    let chapterTitle: String?
    let chapterEndTime: () -> TimeInterval?
    @Binding var readAlongMode: String
    let hasAlignment: Bool
    let onChapters: () -> Void
    /// Dimmed while another file operation runs on the book or the audio
    /// is checked before the align question.
    let canAlign: Bool
    let onAlign: () -> Void
    let onSentenceStep: ((Int) -> Void)?
    let onBedside: (() -> Void)?

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 18) {
                    transport
                    scrubber
                    menus.fixedSize(horizontal: true, vertical: false)
                }
            } else {
                VStack(spacing: 6) {
                    scrubber
                    transport
                    menus
                }
                .frame(maxWidth: 560)
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.vertical, compact ? 5 : 8)
        .frame(maxWidth: .infinity)
        .readerAudioChrome(palette)
    }

    private var transport: some View {
        ReaderTransport(
            bookID: bookID, palette: palette, playSize: compact ? 34 : 52, spacing: compact ? 0 : 20,
            compact: compact
        )
    }

    private var scrubber: some View {
        ReaderAudioScrubber(
            bookID: bookID,
            palette: palette,
            compact: false,
            chapterTitle: chapterTitle,
            chapterEndTime: chapterEndTime
        )
    }

    private var menus: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: compact ? 5 : 8) {
                rateMenu
                sleepMenu
                readAlongMenu
                chaptersButton
                bedsideButton
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    rateMenu
                    sleepMenu
                    readAlongMenu
                }
                HStack(spacing: 8) {
                    chaptersButton
                    bedsideButton
                }
            }
        }
        .menuStyle(.borderlessButton)
        .font((compact ? Font.caption : .footnote).weight(.medium))
    }

    private var chaptersButton: some View {
        Button(action: onChapters) { chip("Chapters") }
            .readerButtonStyle(ink: palette.ink)
    }

    @ViewBuilder
    private var bedsideButton: some View {
        if let onBedside {
            Button(action: onBedside) { chip("Bedside") }
                .readerButtonStyle(ink: palette.ink)
                .accessibilityIdentifier("reader.audio.bedside")
        }
    }

    private var rateMenu: some View {
        Menu {
            ForEach(AudioCoordinator.playbackRates, id: \.self) { rate in
                Button {
                    guard audio.loadedBookID == bookID else { return }
                    audio.setPlaybackRate(rate)
                } label: {
                    Text(formatRate(rate))
                    if audio.engine.rate == rate { Image(systemName: "checkmark") }
                }
            }
        } label: {
            chip(formatRate(audio.engine.rate))
        }
        .disabled(audio.loadedBookID != bookID)
        .accessibilityLabel("Playback speed")
        .accessibilityValue(formatRate(audio.engine.rate))
    }

    private var sleepMenu: some View {
        Menu {
            ReaderSleepTimerActions(engine: audio.engine, chapterEndTime: chapterEndTime)
        } label: {
            chip(audio.sleepRemainingSeconds.map { seconds in
                seconds >= 60 ? "Sleep · \(Int((seconds / 60).rounded(.up)))m" : "Sleep · \(Int(seconds))s"
            } ?? "Sleep")
        }
        .disabled(audio.loadedBookID != bookID)
        .accessibilityLabel("Sleep timer")
    }

    private var readAlongMenu: some View {
        let mode = ReadAlongMode(rawValue: readAlongMode) ?? .off
        return Menu {
            Picker("Read-along", selection: $readAlongMode) {
                ForEach(ReadAlongMode.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
            if let onSentenceStep {
                Section("Sentence") {
                    Button("Previous sentence", systemImage: "backward.frame") { onSentenceStep(-1) }
                    Button("Replay sentence", systemImage: "arrow.counterclockwise") { onSentenceStep(0) }
                    Button("Next sentence", systemImage: "forward.frame") { onSentenceStep(1) }
                    Toggle("Shadowing", isOn: Binding(
                        get: { audio.shadowingEnabled },
                        set: { enabled in
                            if enabled { audio.shadowingEnabled = true }
                            else { audio.disarmShadowing() }
                        }
                    ))
                }
                .disabled(audio.loadedBookID != bookID)
            }
            Button(hasAlignment ? "Re-align audio" : "Align audio", systemImage: "waveform.path", action: onAlign)
                .disabled(!canAlign)
        } label: {
            chip(hasAlignment && mode != .off ? mode.label : "Read-along")
        }
        .accessibilityLabel("Read-along")
        .accessibilityValue(mode.label)
    }

    private func chip(_ title: String) -> some View {
        Text(title)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, compact ? 7 : 11)
            .padding(.vertical, 7)
            .background(palette.line, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func formatRate(_ rate: Float) -> String {
        String(format: "%g×", rate)
    }
}

struct ReaderAudioLoadError: View {
    let palette: ReaderPalette
    let message: String
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.accent)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRetry) {
                Text("Retry")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .foregroundStyle(palette.onAccent)
                    .background(palette.accent, in: Capsule())
            }
            .readerButtonStyle(ink: palette.ink)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .readerAudioChrome(palette)
    }
}

private struct ReaderTransport: View {
    @Environment(AudioCoordinator.self) private var audio
    @State private var skipTapCount = 0

    let bookID: UUID
    let palette: ReaderPalette
    let playSize: CGFloat
    let spacing: CGFloat
    let compact: Bool

    private var isPlaying: Bool { audio.engine.state == .playing }

    private var canPlay: Bool {
        guard audio.loadedBookID == bookID else { return false }
        switch audio.engine.state {
        case .ready, .playing, .paused: return true
        case .idle, .loading, .error: return false
        }
    }

    var body: some View {
        HStack(spacing: spacing) {
            skipButton(forward: false)
            Button {
                guard canPlay else { return }
                audio.toggleReaderPlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize * 0.36, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(width: playSize, height: playSize)
                    .background(palette.accent, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .readerButtonStyle(ink: palette.ink)
            .disabled(!canPlay)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            skipButton(forward: true)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: skipTapCount)
    }

    private func skipButton(forward: Bool) -> some View {
        let label = forward ? "Forward 15 seconds" : "Back 15 seconds"
        return Button {
            guard canPlay, audio.engine.duration > 0 else { return }
            audio.skipReaderPlayback(seconds: forward ? AudioEngine.skipInterval : -AudioEngine.skipInterval)
            skipTapCount += 1
        } label: {
            Image(systemName: forward ? "goforward.15" : "gobackward.15")
                .font(.system(size: compact ? 18 : 23))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .readerButtonStyle(ink: palette.ink)
        .disabled(!canPlay || audio.engine.duration <= 0)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Playback time is sampled into local state. Neither the page nor the
/// transport buttons depend on the engine's per-tick position.
private struct ReaderAudioScrubber: View {
    @Environment(AudioCoordinator.self) private var audio
    @State private var sampledTime: TimeInterval = 0
    @State private var chapterMinutesLeft: Int?
    @GestureState private var scrubFraction: Double?

    let bookID: UUID
    let palette: ReaderPalette
    let compact: Bool
    var chapterTitle: String?
    var chapterEndTime: (() -> TimeInterval?)?

    private var duration: TimeInterval { audio.loadedBookID == bookID ? audio.engine.duration : 0 }
    private var canSeek: Bool { duration > 0 && duration.isFinite }
    private var displayTime: TimeInterval {
        min(duration, scrubFraction.map { $0 * duration } ?? sampledTime)
    }

    var body: some View {
        VStack(spacing: 0) {
            track
            if !compact {
                HStack(spacing: 8) {
                    Text(formatTime(displayTime))
                    Spacer(minLength: 0)
                    chapterStatus
                    Spacer(minLength: 0)
                    Text(formatTime(duration))
                }
                .font(.caption2)
                .foregroundStyle(palette.muted)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }
        }
        .onAppear { samplePlayback() }
        .onChange(of: duration) { samplePlayback() }
        .onReceive(Timer.publish(every: 1.0 / 3.0, on: .main, in: .common).autoconnect()) { _ in
            samplePlayback()
        }
    }

    @ViewBuilder
    private var chapterStatus: some View {
        if let chapterTitle, let chapterMinutesLeft {
            Text("\(chapterTitle) · \(chapterMinutesLeft) min left")
        } else if let chapterMinutesLeft {
            Text("\(chapterMinutesLeft) min left in chapter")
        } else if let chapterTitle {
            Text(chapterTitle)
        }
    }

    private var track: some View {
        GeometryReader { geometry in
            let inset: CGFloat = compact ? 0 : 7
            let width = max(geometry.size.width - 2 * inset, 0)
            let filled = canSeek ? width * CGFloat(displayTime / duration) : 0
            let height: CGFloat = compact ? 3 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(palette.line).frame(width: width, height: height)
                Capsule().fill(palette.accent).frame(width: filled, height: height)
                if !compact && canSeek {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 14, height: 14)
                        .offset(x: filled - 7)
                }
            }
            .frame(height: height)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($scrubFraction) { value, fraction, _ in
                        fraction = fractionAt(value.location.x, inset: inset, width: width)
                    }
                    .onEnded { value in
                        guard canSeek else { return }
                        audio.engine.seek(to: fractionAt(value.location.x, inset: inset, width: width) * duration)
                        samplePlayback()
                    }
            )
        }
        .frame(height: compact ? 44 : 30)
        .allowsHitTesting(canSeek)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audiobook position")
        .accessibilityValue("\(formatTime(displayTime)) of \(formatTime(duration))")
        .accessibilityAdjustableAction { direction in
            guard canSeek else { return }
            switch direction {
            case .increment: audio.skipReaderPlayback(seconds: AudioEngine.skipInterval)
            case .decrement: audio.skipReaderPlayback(seconds: -AudioEngine.skipInterval)
            @unknown default: return
            }
            samplePlayback()
        }
        .accessibilityHidden(!canSeek)
    }

    private func fractionAt(_ x: CGFloat, inset: CGFloat, width: CGFloat) -> Double {
        Double(min(max((x - inset) / max(1, width), 0), 1))
    }

    private func samplePlayback() {
        guard canSeek else {
            sampledTime = 0
            chapterMinutesLeft = nil
            return
        }
        sampledTime = audio.engine.currentTime
        if let end = chapterEndTime?(), end.isFinite, end > sampledTime, audio.engine.rate > 0 {
            let wallClockSeconds = (end - sampledTime) / Double(audio.engine.rate)
            chapterMinutesLeft = max(1, Int((wallClockSeconds / 60).rounded(.up)))
        } else {
            chapterMinutesLeft = nil
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let minutes = (total / 60) % 60
        let seconds = total % 60
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

private extension View {
    func readerAudioChrome(_ palette: ReaderPalette) -> some View {
        // The chrome tint is translucent. Paper beneath it keeps the page's
        // text from showing through behind the controls.
        background(palette.chrome)
            .background(palette.paper)
            .overlay(alignment: .top) { palette.line.frame(height: 1).allowsHitTesting(false) }
    }
}
#endif

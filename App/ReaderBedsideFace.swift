import SwiftUI

struct ReaderBedsideFace: View {
    let title: String
    let author: String
    let coverData: Data?
    let passage: Text?
    let chapterTitle: String?
    let chapterProgress: Double?
    let sleepRemaining: TimeInterval?
    let isPlaying: Bool
    let palette: ReaderPalette
    let togglePlayback: () -> Void
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cover: Image?

    var body: some View {
        VStack(spacing: 0) {
            closeButton
            GeometryReader { geometry in
                let isWide = geometry.size.width >= 540 && !typeSize.isAccessibilitySize
                let layout = isWide
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))

                ScrollView {
                    layout {
                        bookDetails(coverHeight: isWide ? min(180, geometry.size.height * 0.48) : 128)
                            .frame(maxWidth: isWide ? 170 : .infinity, alignment: .leading)
                        listeningDetails
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: 820)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(minHeight: geometry.size.height)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(palette.paper.ignoresSafeArea())
        .readerAppearance(palette)
        .task(id: coverData) { cover = coverData.flatMap { Image(platformData: $0) } }
        .accessibilityAction(.escape, close)
        .accessibilityIdentifier("readerBedsideFace")
    }

    private var closeButton: some View {
        Button(action: close) {
            Label("Close Bedside", systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(palette.chrome, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("closeBedside")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 16)
    }

    private func bookDetails(coverHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cover {
                cover.resizable()
                    .scaledToFit()
                    .frame(maxHeight: coverHeight)
                    .clipShape(.rect(cornerRadius: 8))
                    .opacity(palette.isDark ? 0.72 : 1)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.headline)
            if !author.isEmpty {
                Text(author)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var listeningDetails: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let passage {
                passage
                    .font(.system(.largeTitle, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bedsidePassage")
            }
            if let chapterTitle, !chapterTitle.isEmpty {
                Text(chapterTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.muted)
            }
            if let chapterProgress, chapterProgress.isFinite {
                ProgressView(value: min(max(chapterProgress, 0), 1))
                    .accessibilityLabel("Chapter progress")
                    .accessibilityIdentifier("bedsideChapterProgress")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    playPause
                    sleepCountdown
                }
                VStack(alignment: .leading, spacing: 12) {
                    playPause
                    sleepCountdown
                }
            }
        }
    }

    private var playPause: some View {
        Button(action: togglePlayback) {
            Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                .font(.headline)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .foregroundStyle(palette.onAccent)
                .background(palette.accent, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bedsidePlayback")
    }

    @ViewBuilder
    private var sleepCountdown: some View {
        if let sleepRemaining, sleepRemaining.isFinite {
            let remaining = Duration.seconds(max(0, sleepRemaining).rounded(.up))
            let countdown = remaining.formatted(.time(pattern: .hourMinuteSecond))
            Label(countdown, systemImage: "moon.zzz")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(palette.muted)
                .accessibilityLabel("Sleep timer")
                .accessibilityValue(countdown)
        }
    }
}

import SwiftUI
import SwiftData
import InkAndEchoCore

struct AlignmentProgressView: View {
    let alignment: AlignmentCoordinator
    let palette: ReaderPalette
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        GeometryReader { geometry in
            let division = SurfaceDivisionLayout(geometry: geometry)
            let layout = division.map { AnyLayout($0) } ?? AnyLayout(VStackLayout())
            layout {
                scrollPane {
                    VStack(alignment: .leading, spacing: 20) {
                        status
                        if division == nil { actionGroup }
                    }
                }
                if division != nil {
                    scrollPane { actionGroup }
                }
            }
        }
        .background(palette.paper.ignoresSafeArea())
        .readerAppearance(palette)
        // Covers the whole window: VoiceOver stays inside it (XCUITest does
        // not show the trait's effect; check on a device).
        .accessibilityAddTraits(.isModal)
        .onAppear { titleFocused = true }
    }

    private var status: some View {
        Group {
            Image(systemName: "waveform")
                .font(.title2)
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Aligning audiobook")
                    .font(.system(.largeTitle, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("alignment.progress")
                if let title = alignment.currentBookTitle {
                    Text(title).foregroundStyle(palette.muted)
                }
            }
            palette.line.frame(height: 1).accessibilityHidden(true)
            progress
            if alignment.lowMatchWarning != nil {
                Label(
                    "Very few matches so far. Check that this audiobook matches the book.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .foregroundStyle(palette.ink)
            }
        }
    }

    private var actionGroup: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { actions }
            VStack(alignment: .leading, spacing: 12) { actions }
        }
    }

    private func scrollPane<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: 460, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .clipped()
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            let fraction = alignment.stage?.progressFraction
            HStack {
                Text(statusMessage)
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 8)
                if let fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .foregroundStyle(palette.accent)
                }
            }
            .font(.callout)
            if let fraction {
                ProgressView(value: fraction)
            } else if !alignment.isPaused {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var statusMessage: String {
        if alignment.requiresManualResume { return "Alignment was interrupted. Resume when ready." }
        if alignment.isPaused { return "Waiting to resume…" }
        return alignment.stage?.displayText ?? "Preparing…"
    }

    @ViewBuilder
    private var actions: some View {
        if alignment.requiresManualResume {
            Button {
                alignment.resumeManually(modelContext: modelContext)
            } label: {
                Text("Resume alignment")
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .foregroundStyle(palette.onAccent)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        Button(action: alignment.continueInBackground) {
            Text("Continue in background")
                .fontWeight(.semibold)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .foregroundStyle(palette.onAccent)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("alignment.background")
        Button("Cancel alignment", role: .destructive, action: alignment.cancel)
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("alignment.cancel")
    }
}

struct AlignmentResultBanner: View {
    let notice: AlignmentNotice
    let palette: ReaderPalette
    var isBackup = false
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: notice.failed ? "exclamationmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.failed ? (isBackup ? "Sync backup issue" : "Alignment failed") : notice.bookTitle)
                    .font(.headline)
                if notice.failed { Text(notice.bookTitle).foregroundStyle(palette.muted) }
                Text(notice.message).foregroundStyle(palette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(isBackup ? "syncBackup.result" : "alignment.result")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isBackup ? "Dismiss sync backup result" : "Dismiss alignment result")
        }
        .font(.callout)
        .padding(16)
        .frame(maxWidth: 460)
        .background(palette.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line) }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .readerAppearance(palette)
    }
}

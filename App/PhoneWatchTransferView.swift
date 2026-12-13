#if os(iOS) && !targetEnvironment(macCatalyst)
import InkAndEchoCore
import SwiftData
import SwiftUI

struct PhoneWatchBookAction: View {
    let bookID: UUID
    @Environment(\.modelContext) private var modelContext
    @Environment(PhoneWatchTransfers.self) private var transfers: PhoneWatchTransfers?

    var body: some View {
        if let transfers {
            Button {
                guard let book = modelContext.book(withID: bookID), book.audiobookFileURL != nil else { return }
                transfers.sendFromPhone(book)
            } label: {
                Label("Send to Watch", systemImage: "applewatch")
            }
        }
    }
}

struct PhoneWatchTransferSheet: ViewModifier {
    @Bindable var transfers: PhoneWatchTransfers
    @Environment(\.colorScheme) private var appScheme
    @Environment(\.deviceColorScheme) private var deviceScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var removal: WatchDownloadMetadata?
    private var preferences = ReaderPreferences()

    func body(content: Content) -> some View {
        let palette = preferences.palette(scheme: deviceScheme ?? appScheme)
        content.sheet(item: $transfers.presentedBook) { book in
            NavigationStack {
                Form {
                    Section {
                        Text(book.title).font(.headline)
                        if let transfer = transfers.snapshot(for: book.id) {
                            status(transfer, palette: palette)
                        } else if let message = transfers.failureMessage {
                            Text(message).foregroundStyle(palette.muted)
                            Button("Try Again") { transfers.retry(book.id) }
                        }
                    }
                    .listRowBackground(palette.chrome)
                    .listRowSeparatorTint(palette.line)
                }
                .scrollContentBackground(.hidden)
                .background(palette.paper)
                .navigationTitle("Apple Watch")
                .navigationBarTitleDisplayMode(.inline)
                .appNavigationBar(AppTheme(readerPalette: palette))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { transfers.presentedBook = nil }
                    }
                }
            }
            .readerAppearance(palette)
            .presentationBackground(palette.paper)
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        }
    }

    @ViewBuilder
    private func status(_ transfer: WatchTransferSnapshot, palette: ReaderPalette) -> some View {
        switch transfer.phase {
        case .preparing, .transferring, .installing:
            ProgressView(value: transfer.progress) { Text(label(for: transfer.phase)) }
            Button("Cancel Download", role: .cancel) { transfers.cancel(transfer) }
        case .installed:
            if let copy = transfer.installedMetadata, transfers.pendingRemovals.contains(copy) {
                Text("Removing from Apple Watch")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Removing from Apple Watch")
                Button(role: .cancel) {
                    transfers.setRemovalPending(false, for: copy)
                } label: {
                    Text("Cancel Removal")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(palette.accent)
                }
                .accessibilityLabel("Cancel Removal")
            } else {
                Label("Available on Apple Watch", systemImage: "checkmark.circle")
                Button {
                    transfers.retry(transfer.book.id)
                } label: {
                    Text("Send Again")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(palette.accent)
                }
                if let copy = transfer.installedMetadata {
                    Button(role: .destructive) {
                        removal = copy
                    } label: {
                        Text("Remove from Apple Watch")
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.red)
                    }
                    .accessibilityLabel("Remove from Apple Watch")
                    .alert("Remove from Apple Watch?", isPresented: Binding(
                        get: { removal == copy },
                        set: { if !$0 { removal = nil } }
                    ), presenting: removal) { target in
                        Button("Cancel", role: .cancel) {}
                        Button("Remove Download", role: .destructive) {
                            transfers.setRemovalPending(true, for: target)
                        }
                    } message: { _ in
                        Text(transfer.book.title)
                    }
                }
            }
            if let message = transfers.failureMessage { Text(message).foregroundStyle(palette.muted) }
        case .failed, .cancelled, .removed, .sourceChanged:
            Text(transfers.failureMessage ?? message(for: transfer))
                .foregroundStyle(palette.muted)
            Button(transfer.phase == .removed || transfer.phase == .sourceChanged ? "Send to Watch" : "Try Again") {
                transfers.retry(transfer.book.id)
            }
        }
    }

    private func message(for transfer: WatchTransferSnapshot) -> String {
        switch transfer.problem {
        case .openIPhone: "Try again and leave Echoleaf open on iPhone while it prepares the audiobook."
        case .transferInterrupted: "The audiobook transfer was interrupted. Try sending it again."
        case nil: label(for: transfer.phase)
        }
    }

    private func label(for phase: WatchTransferPhase) -> String {
        switch phase {
        case .preparing: "Preparing Audiobook"
        case .transferring: "Sending to Apple Watch"
        case .installing: "Waiting for Apple Watch to Finish Installing"
        case .installed: "Available on Apple Watch"
        case .failed: "The audiobook couldn’t be sent. Try again."
        case .cancelled: "Download Cancelled"
        case .removed: "Removed from Apple Watch"
        case .sourceChanged: "The audiobook changed on iPhone. Send the new version to Apple Watch."
        }
    }
}
#endif

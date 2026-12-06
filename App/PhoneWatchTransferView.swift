#if os(iOS) && !targetEnvironment(macCatalyst)
import InkAndEchoCore
import SwiftUI

struct PhoneWatchBookAction: View {
    let book: Book
    @Environment(PhoneWatchTransfers.self) private var transfers: PhoneWatchTransfers?

    var body: some View {
        if let transfers, book.audiobookFileURL != nil {
            Button {
                transfers.sendFromPhone(book)
            } label: {
                Label("Send to Watch", systemImage: "applewatch")
            }
        }
    }
}

struct PhoneWatchTransferSheet: ViewModifier {
    @Bindable var transfers: PhoneWatchTransfers

    func body(content: Content) -> some View {
        content.sheet(item: $transfers.presentedBook) { book in
            NavigationStack {
                Form {
                    Section {
                        Text(book.title).font(.headline)
                        if let transfer = transfers.snapshot(for: book.id) {
                            status(transfer)
                        } else if let message = transfers.failureMessage {
                            Text(message).foregroundStyle(.secondary)
                            Button("Try Again") { transfers.retry(book.id) }
                        }
                    }
                }
                .navigationTitle("Apple Watch")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { transfers.presentedBook = nil }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    @ViewBuilder
    private func status(_ transfer: WatchTransferSnapshot) -> some View {
        switch transfer.phase {
        case .preparing, .transferring, .installing:
            ProgressView(value: transfer.progress) { Text(label(for: transfer.phase)) }
            Button("Cancel Download", role: .cancel) { transfers.cancel(transfer) }
        case .installed:
            Label("Available on Apple Watch", systemImage: "checkmark.circle")
            if let message = transfers.failureMessage { Text(message).foregroundStyle(.secondary) }
        case .failed, .cancelled:
            Text(transfers.failureMessage ?? label(for: transfer.phase))
                .foregroundStyle(.secondary)
            Button("Try Again") { transfers.retry(transfer.book.id) }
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
        }
    }
}
#endif

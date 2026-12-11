import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A book prompt uses the same colors as the reader even when the app has
/// forced a different light/dark appearance for its own screens.
struct ReaderDialog: View {
    let title: String
    let message: String
    let palette: ReaderPalette
    var confirmTitle = "OK"
    var cancelTitle: String?
    let onConfirm: () -> Void
    var onCancel: (() -> Void)?
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
                .accessibilityHidden(true)
            GeometryReader { geometry in
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let safe = geometry.duoDivision()?.presentationRegion(in: bounds) ?? bounds
                dialogCard
                    .frame(width: safe.width, height: safe.height)
                    .clipped()
                    .position(x: safe.midX, y: safe.midY)
            }
        }
        .readerAppearance(palette)
        .accessibilityAddTraits(.isModal)
        .onAppear { titleFocused = true }
    }

    private var dialogCard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                if !message.isEmpty {
                    Text(message)
                        .foregroundStyle(palette.muted)
                }
                palette.line.frame(height: 1).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { buttons }
                    VStack(alignment: .trailing, spacing: 12) { buttons }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(24)
            .frame(maxWidth: 420)
            .background(palette.paper, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line) }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private var buttons: some View {
        if let cancelTitle, let onCancel {
            Button(cancelTitle, role: .cancel, action: onCancel)
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        }
        Button(confirmTitle, action: onConfirm)
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .foregroundStyle(palette.onAccent)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 8))
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("reader.dialog.confirm")
    }
}

#if !targetEnvironment(macCatalyst)
struct ReaderFileImporter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let contentTypes: [UTType]
    var allowsMultipleSelection = false
    let palette: ReaderPalette
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter() }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.request = isPresented ? self : nil
        Task { @MainActor [weak presenter] in presenter?.presentPickerIfNeeded() }
    }

    final class Presenter: UIViewController, UIDocumentPickerDelegate {
        var request: ReaderFileImporter?
        private weak var picker: UIDocumentPickerViewController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentPickerIfNeeded()
        }

        func presentPickerIfNeeded() {
            guard let request, viewIfLoaded?.window != nil, picker == nil else { return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: request.contentTypes, asCopy: false)
            picker.allowsMultipleSelection = request.allowsMultipleSelection
            picker.overrideUserInterfaceStyle = request.palette.interfaceStyle
            picker.view.tintColor = UIColor(request.palette.accent)
            picker.delegate = self
            self.picker = picker
            present(picker, animated: true)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish()?.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            _ = finish()
        }

        private func finish() -> ReaderFileImporter? {
            let finished = request
            request = nil
            finished?.isPresented = false
            return finished
        }
    }
}
#endif

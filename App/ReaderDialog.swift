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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($titleFocused)
                    Text(message)
                        .foregroundStyle(palette.muted)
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
        .readerAppearance(palette)
        .accessibilityAddTraits(.isModal)
        .onAppear { titleFocused = true }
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

struct ReaderFileImporter: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    var allowsMultipleSelection = false
    let palette: ReaderPalette
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {
        picker.overrideUserInterfaceStyle = palette.interfaceStyle
        picker.view.tintColor = UIColor(palette.accent)
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

struct MacWindowChrome: UIViewRepresentable {
    static let minimumSize = CGSize(width: 700, height: 520)

    let title: String
    let hidesTitle: Bool

    func makeUIView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ChromeView, context: Context) {
        guard view.windowTitle != title || view.hidesWindowTitle != hidesTitle else { return }
        view.windowTitle = title
        view.hidesWindowTitle = hidesTitle
        view.updateTitle()
    }

    final class ChromeView: UIView {
        var windowTitle = "Echoleaf"
        var hidesWindowTitle = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            scene.sizeRestrictions?.minimumSize = MacWindowChrome.minimumSize
            if scene.traitCollection.userInterfaceIdiom == .mac {
                scene.titlebar?.toolbarStyle = .unified
            }
            updateTitle()
        }

        func updateTitle() {
            // UIKit can lay out the navigation stack again after a title
            // change. Keep the write outside the SwiftUI update pass.
            Task { @MainActor in
                guard let scene = window?.windowScene else { return }
                if scene.title != windowTitle { scene.title = windowTitle }
                let visibility: UITitlebarTitleVisibility = hidesWindowTitle ? .hidden : .visible
                if scene.titlebar?.titleVisibility != visibility { scene.titlebar?.titleVisibility = visibility }
            }
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

struct MacWindowChrome: UIViewRepresentable {
    let title: String

    func makeUIView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ChromeView, context: Context) {
        view.windowTitle = title
        view.updateTitle()
    }

    final class ChromeView: UIView {
        var windowTitle = "Echoleaf"

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            scene.titlebar?.toolbarStyle = .unified
            updateTitle()
        }

        func updateTitle() {
            guard let scene = window?.windowScene, scene.title != windowTitle else { return }
            scene.title = windowTitle
        }
    }
}
#endif

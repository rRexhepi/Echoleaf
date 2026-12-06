import SwiftUI

@MainActor
struct LibraryCommands {
    var importBook: (() -> Void)?
    var showSettings: (() -> Void)?
    var togglePlayback: (() -> Void)?
    let isPlaying: Bool
}

extension FocusedValues {
    @Entry var libraryCommands: LibraryCommands?
}

#if !targetEnvironment(macCatalyst)
import UIKit

struct IPadSettingsCommands: Commands {
    @FocusedValue(\.libraryCommands) private var library

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                Button("Settings…") { library?.showSettings?() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(library?.showSettings == nil)
            }
        }
    }
}
#endif

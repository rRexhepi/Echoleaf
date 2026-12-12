import SwiftUI

@MainActor
struct LibraryCommands {
    var importBook: (() -> Void)?
    var showSettings: (() -> Void)?
    #if targetEnvironment(macCatalyst)
    var showHelp: (() -> Void)?
    var backUpLibrary: (() -> Void)?
    var restoreLibrary: (() -> Void)?
    #endif
    var togglePlayback: (() -> Void)?
    let isPlaying: Bool
}

extension FocusedValues {
    @Entry var libraryCommands: LibraryCommands?
}

extension EnvironmentValues {
    @Entry var libraryPresentationActive = false
}

#if !targetEnvironment(macCatalyst)
import UIKit

struct IPadSettingsCommands: Commands {
    @FocusedValue(\.libraryCommands) private var library
    @FocusedValue(\.readerModalActive) private var readerModalActive

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                Button("Settings…") { library?.showSettings?() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(library?.showSettings == nil || readerModalActive == true)
            }
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

struct MacCommands: Commands {
    @FocusedValue(\.libraryCommands) private var library
    @FocusedValue(\.readerCommands) private var reader
    @FocusedValue(\.readerModalActive) private var readerModalActive
    @FocusedValue(\.readerBookmarkCommand) private var bookmark

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            command("Settings…", action: readerModalActive == true ? nil : library?.showSettings)
                .keyboardShortcut(",", modifiers: .command)
        }

        // Replacing these groups preserves command order on Catalyst.
        CommandGroup(replacing: .newItem) {
            command("Import Book…", action: readerModalActive == true ? nil : library?.importBook)
            command("Attach Audiobook…", action: reader?.attachAudiobook)
        }

        CommandGroup(replacing: .importExport) {
            command("Export Sync Backup…", action: reader?.exportSyncBackup)
            command("Import Sync Backup…", action: reader?.importSyncBackup)
            Divider()
            command("Back Up Library…", action: readerModalActive == true ? nil : library?.backUpLibrary)
            command("Restore from Backup…", action: readerModalActive == true ? nil : library?.restoreLibrary)
        }

        CommandMenu("Playback") {
            command(isPlaying ? "Pause" : "Play", action: playbackAction)
                .keyboardShortcut(.space, modifiers: [])
            command("Skip Back 15 Seconds", action: reader?.skipBack)
            command("Skip Forward 15 Seconds", action: reader?.skipForward)
            Divider()
            command("Faster", action: reader?.faster)
            command("Slower", action: reader?.slower)
            Divider()
            command("Sleep Timer…", action: reader?.sleepTimer)
            command("Go to Chapter…", action: reader?.goToChapter)
        }

        CommandGroup(before: .toolbar) {
            command("Show/Hide Reader Controls", action: reader?.toggleControls)
                .keyboardShortcut("r", modifiers: [.command, .shift])
            command(LocalizedStringKey(bookmark?.title ?? "Bookmark This Page"), action: reader == nil ? nil : bookmark?.action)
                .keyboardShortcut("d", modifiers: .command)
            command("Show Bookmarks & Notes", action: reader?.showBookmarks)
                .keyboardShortcut("b", modifiers: [.option, .command])
            command("Reading Settings…", action: reader?.openTypography)
            command("Larger Text", action: reader?.increaseTextSize)
                .keyboardShortcut("=", modifiers: .command)
            command("Smaller Text", action: reader?.decreaseTextSize)
                .keyboardShortcut("-", modifiers: .command)
            Divider()
            command("Page Turn", action: reader?.cyclePageTurn)
            command("Read-along Mode", action: reader?.cycleReadAlong)
        }

        CommandGroup(replacing: .help) {
            command(LocalizedStringKey(EcholeafHelpContent.title), action: readerModalActive == true ? nil : library?.showHelp)
            supportLink("Report a Problem", url: SupportLinks.report)
            supportLink("Email the Developer", url: SupportLinks.email)
            supportLink("Privacy Policy", url: SupportLinks.privacy)
        }
    }

    private var playbackAction: (() -> Void)? {
        reader?.togglePlayback ?? library?.togglePlayback
    }

    private var isPlaying: Bool {
        reader?.togglePlayback == nil ? library?.isPlaying == true : reader?.isPlaying == true
    }

    private func command(_ title: LocalizedStringKey, action: (() -> Void)?) -> some View {
        Button(title) { action?() }
            .disabled(action == nil)
    }

    private func supportLink(_ title: LocalizedStringKey, url: URL) -> some View {
        Button(title) { UIApplication.shared.open(url) }
    }
}
#endif

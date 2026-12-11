import SwiftUI

@MainActor
struct ReaderCommands {
    let title: String
    let isPlaying: Bool
    var attachAudiobook: (() -> Void)?
    var exportSyncBackup: (() -> Void)?
    var importSyncBackup: (() -> Void)?
    var togglePlayback: (() -> Void)?
    var skipBack: (() -> Void)?
    var skipForward: (() -> Void)?
    var faster: (() -> Void)?
    var slower: (() -> Void)?
    var sleepTimer: (() -> Void)?
    var goToChapter: (() -> Void)?
    var toggleControls: (() -> Void)?
    var bookmarkPage: (() -> Void)?
    var showBookmarks: (() -> Void)?
    var openTypography: (() -> Void)?
    var increaseTextSize: (() -> Void)?
    var decreaseTextSize: (() -> Void)?
    var cyclePageTurn: (() -> Void)?
    var cycleReadAlong: (() -> Void)?
}

private struct ReaderCommandsKey: FocusedValueKey {
    typealias Value = ReaderCommands
}

private struct ReaderModalActiveKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var readerCommands: ReaderCommands? {
        get { self[ReaderCommandsKey.self] }
        set { self[ReaderCommandsKey.self] = newValue }
    }

    var readerModalActive: Bool? {
        get { self[ReaderModalActiveKey.self] }
        set { self[ReaderModalActiveKey.self] = newValue }
    }
}

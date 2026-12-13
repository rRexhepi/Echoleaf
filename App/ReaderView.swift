import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import InkAndEchoCore
#if os(iOS)
import UIKit
#endif

struct ReaderView: View {
    let book: Book

    @Environment(\.modelContext) var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.deviceColorScheme) private var deviceScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) var switchControlEnabled
    @Environment(\.libraryPresentationActive) private var libraryPresentationActive
    @Environment(\.hasDuoHinge) var hasDuoHinge
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @Environment(PhoneWatchTransfers.self) private var watchTransfers: PhoneWatchTransfers?
    #endif
    #if targetEnvironment(macCatalyst)
    @Environment(MacAudiobookHandoff.self) private var audiobookHandoff: MacAudiobookHandoff?
    @State private var finishedLoadingBookID: UUID?
    @State private var opensTypographyWhenAnchorIsReady = false
    @State var macReaderCommandLayout = ReaderCommandLayout(adaptiveSinglePage: false, canExpandRail: false)
    #endif

    @State var segments: [TextSegment] = []
    @State private var leadingCoverSegment: TextSegment?
    @State var selectedSegmentID: String?
    @State var loadingSegments = true
    @State var loadError: String?

    /// The shared, app-owned engine (lives in `AudioCoordinator`). The
    /// computed `engine` below keeps every existing `engine.foo` call working
    /// while the instance now outlives this view — audio keeps playing when
    /// the reader is popped.
    let audio: AudioCoordinator
    var engine: AudioEngine { audio.engine }
    /// True when the engine is loaded with THIS book's audiobook. Gates
    /// read-along, audio-position saving, and live transport UI — in
    /// background mode the engine may be playing a different book.
    var audioIsThisBook: Bool { book.isInLibrary && audio.isLoaded(book) }
    @State var showAudioImporter = false
    @Binding var libraryAudioRequest: ReaderAudioRequest?
    @State private var offersAudiobookAfterImport = false
    @State var attachError: String?
    /// Multi-file pick: resolved playback order awaiting the user's confirm.
    @State var pendingAudioParts: [URL]?
    /// Non-nil while conversion or stitching runs; drives the attach bar's
    /// progress + Cancel rendering.
    @State var attachProgress: Double?
    @State var attachTask: Task<Void, Never>?
    @State private var attachRevision = UUID()
    @State private var showSyncBackupImporter = false
    @State private var syncBackupError: String?
    @State var syncBackupWorkingMessage: String?
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @State private var syncBackupShare: SyncBackupShare?
    #else
    @State private var showSyncBackupExporter = false
    @State private var syncBackupDocument: LibraryBackupDocument?
    #endif
    /// One-shot alert when a SwiftData save fails. Annotation and progress
    /// writes used `try?` — a persistent failure (disk full beside multi-GB
    /// audiobooks) silently discarded highlights/notes/positions while the
    /// UI confirmed them.
    @State var persistError: String?

    @State var alignmentMap: AlignmentMap?
    @State var displayedAlignmentFileRevision = 0
    /// Alignment progress + completion banner are sourced from the
    /// app-level `AlignmentCoordinator`. Going `back` while alignment is
    /// running pops this view but the coordinator keeps the job alive.
    let alignment: AlignmentCoordinator

    var alignmentRunning: Bool { book.isInLibrary && alignment.isRunning(for: book.id) }
    var alignmentStage: AlignmentStage { alignment.stage ?? .aligning }
    /// Transcription frontier (audio seconds) of a live partial alignment
    /// for THIS book; nil once the job completes or when another book's
    /// job is running. Everything at or past it is "not synced yet".
    var partialFrontier: Double? {
        guard alignmentRunning, alignment.partialMap != nil else { return nil }
        return alignment.partialCoveredThrough
    }
    /// Transient reader notice (e.g. tapping a not-yet-synced word during a
    /// running alignment). Auto-clears; rendered in the banner slot.
    @State var seekNotice: String?
    @State var alignmentPrompt: AlignmentConsent?
    /// Set while the audio is checked against cached transcripts before the
    /// align question; the Align entries wait for it.
    @State var checkingAlignmentModel = false
    @AppStorage(AppSettings.alignmentChoiceKey) private var alignmentChoice: AlignmentChoice = .normal

    @State var noteAnchor: ParagraphAnchor?
    @State var noteEditingExisting: Annotation?
    @State var noteText: String = ""
    @State var viewingNote: Annotation?
    @State var showAnnotationsSheet = false

    /// Bumped on every annotation mutation. SwiftData relationship reads
    /// (`book.annotations`) don't reliably trigger SwiftUI body re-evaluation
    /// in iOS 17, so we bind page identity to this counter and increment it
    /// from every insert/delete/edit. Without it, highlights/notes/bookmarks
    /// save correctly but the page surface doesn't refresh until the next
    /// app launch.
    @State var annotationRevision: Int = 0

    private var readerPreferences = ReaderPreferences()
    var paginated: Bool { !(readerGeometry?.scroll ?? readerPreferences.scroll) }
    private var readerScheme: ColorScheme { deviceScheme ?? colorScheme }
    var readerPalette: ReaderPalette { readerPreferences.palette(scheme: readerScheme) }
    var readerPaletteKey: String {
        switch readerPreferences.theme {
        case .system: "system-\(readerScheme)"
        case .custom: "custom-\(readerPreferences.customTheme.hex)"
        default: readerPreferences.theme.rawValue
        }
    }
    var readerIsPreparingPages: Bool { !segments.isEmpty && flatPageBoundaries.isEmpty }
    @AppStorage(AppSettings.readAlongModeKey) var readAlongModeRaw: String = AppSettings.initialReadAlongModeRaw()
    /// Three-way read-along mode (off / word / sentence). Replaces the old
    /// wordHighlighting bool; `initialReadAlongModeRaw` migrates it.
    var readAlongMode: ReadAlongMode { ReadAlongMode(rawValue: readAlongModeRaw) ?? .off }
    /// When on, opening a different audiobook leaves the current one playing
    /// in the background instead of switching. See `AudioCoordinator`.
    @AppStorage(AppSettings.backgroundAudioKey) var backgroundAudioEnabled: Bool = false
    @AppStorage(AppSettings.animationsEnabledKey) var animationsEnabled: Bool = true
    @State var showTypographyPopover = false
    @State private var showCustomTypographyEditor = false
    @FocusState private var typographyFocused: Bool
    @State var showReaderOptions = false
    @State var readerOptionAction: (@MainActor () -> Void)?
    @State var readerOptionsHeight: CGFloat = 360
    @State var currentPageIndex: Int = 0
    @State var sidebarTab: SidebarTab = .chapters
    @FocusState var pageFocused: Bool

    #if os(iOS)
    @State var iosSidebarVisible: Bool = false
    @State var iosShowChapterSheet: Bool = false
    @State var iosShowAudioSheet: Bool = false
    @State var iosShowSettings: Bool = false
    @State var bedsidePresentation: ReaderBedsidePresentation?
    @State var duoTentCandidate = false
    @State private var dismissedBedsideInTent = false
    /// iPhone ambient mode: when true, the header + audio bar slide off so
    /// the page is the only thing on screen. Tap the page to toggle.
    @State var iosChromeHidden = false
    @AppStorage(AppSettings.readerControlsHintShownKey) private var readerControlsHintShown = false
    @State var chromeAutoHide = ReaderChromeAutoHide()
    @State private var openingPageIndex: Int?
    /// Keyboard and desktop controls use the active pager's own flip action.
    @State var iosFlipController: ((Bool) -> Bool)?
    @State var iosSpreadFlipController: ((Bool) -> Bool)?
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) var readerReduceMotion
    @Environment(\.dismiss) var iosDismiss
    #endif

    /// Stored on an `@Observable` class so writes invalidate only the views
    /// that actually read `current` (the visible `ParagraphRow`s) — not
    /// `ReaderView.body`, which would otherwise rebuild the entire reader
    /// (PVC, audio bar, scroll view) on every word change during aligned
    /// audio playback.
    @State var activeWordTracker = ActiveWordTracker()
    /// Read-along page-follow bookkeeping. `drivenPage` is the page the
    /// narration-follow last set, so a `currentPageIndex` change to anything
    /// else reads as a manual turn and suspends follow briefly. A plain class
    /// in `@State` (same pattern as `wordLayoutCache`): nothing in `body`
    /// reads these, so writes — which arrive per touch-move event from the
    /// scroll-suspension gesture — must not invalidate the view tree.
    @State var followState = FollowState()
    @State private var scrollFollowTarget: ReaderScrollFollowTarget?
    @State private var scrollPosition = ReaderScrollPosition()
    @State private var scrollTargetWord: Int?
    @State private var scrollRestoreGeneration = 0
    @State private var completedScrollSeek: ReaderScrollSeek?
    @State private var scrollSaveTask: Task<Void, Never>?
    @State private var didRestoreProgress = false
    @State private var readerDataLoaded = false
    @State private var readerChapters: [String: ReaderChapter] = [:]
    @State private var bookWordCount = 0

    /// Pre-filtered + pre-sorted anchors per segment. Built once when the
    /// alignment map loads (or changes) and looked up by segment ID in
    /// O(1). The previous code re-filtered the *entire* `map.words` list
    /// (10s of thousands of entries on a long audiobook) every audio tick
    /// — 10 Hz × O(N) blocked the main thread enough to freeze playback.
    @State var anchorsBySegment: [String: [WordAnchor]] = [:]
    /// Monotonic token for `applyAlignmentMap`: the off-main index build of
    /// a superseded apply must not clobber its successor's state.
    @State var alignmentApplyGeneration = 0
    /// Every book word with its narration start time, flattened across all
    /// chapters and time-sorted. The read-along highlight binary-searches this.
    @State var denseWords: [DenseWord] = []
    /// Chapters whose matched fraction fell under the rough threshold:
    /// word highlighting is disabled there (honest no-highlight beats
    /// confidently wrong) and the chapter drawer shows a warning dot.
    @State var roughSegments: Set<String> = []
    /// Memoized word→paragraph / word→page tables for the current chapter and
    /// pagination budget. A plain class held in `@State` on purpose: refreshing
    /// it is invisible to SwiftUI (it's a derived cache, not view state), so it
    /// can rebuild during body evaluation — the DEBUG HUD consults it there —
    /// without illegal state writes, and narration-follow can consult it per
    /// word change without re-rendering the reader.
    @State var wordLayoutCache = SegmentWordLayoutCache()
    /// True while `restoreProgress` is mid-flight. Suppresses the
    /// `selectedSegmentID → currentPageIndex = 0` reset so the restored
    /// page index survives the chapter assignment.
    @State var isRestoringProgress: Bool = false
    private struct ChapterSelection: Equatable {
        let segmentID: String?
        let restoring: Bool
    }

    /// Chapter page counts under the committed geometry and typography.
    @State var flatPageBoundaries: [(segmentID: String, count: Int)] = []
    @State var flatBoundariesUseSpread: Bool = false
    @State var readerPagePairing = ReaderPagePairing()
    @State private var readerGeometry: ReaderGeometry?
    @State var readerAudioClearance: CGFloat?
    /// The collapsed capsule's strip, its 6 points of outer padding included.
    @State var readerCapsuleHeight: CGFloat?
    @State var playerCover = ReaderPlayerCover()
    @State var readerExpandedDeckHeight: CGFloat = 0
    var committedAudioClearance: CGFloat { readerGeometry?.audioClearance ?? 0 }

    func attachedAudioClearance(reservingExpandedDeck: Bool) -> CGFloat? {
        guard book.audiobookFileURL != nil else { return 0 }
        return readerAudioClearance.map { compactHeight in
            reservingExpandedDeck ? max(compactHeight, readerExpandedDeckHeight) : compactHeight
        }
    }
    @State private var readerSlot: ReaderSlot?
    @State private var committedDisplayArea: ReaderDisplayArea?
    @State private var duoContinuity = ReaderDuoContinuity()
    @State var paginationRevision = 0
    @State private var paginationTask: Task<Void, Never>?
    @State private var paginationRequestID = 0
    @State private var readerPages: [String: [PageContent]] = [:]
    @State private var readingAnchor: (segmentID: String, pageIndex: Int, word: Int)?
    @State private var readerIsVisible = false
    @State private var savedTextPosition: SavedTextPosition?
    @State private var backupRestore = BackupRestoreSession()
    #if targetEnvironment(macCatalyst)
    @State private var showChapterPicker = false
    @State private var showSleepTimer = false
    #endif
    var body: some View {
        // A pushed destination can outlive the library selection through
        // the pop animation. Removing its content still runs onDisappear.
        if book.isInLibrary { readerContent }
    }

    @ViewBuilder
    private var readerContent: some View {
        let dialog = readerDialog
        let reader = presentPhoneTypography(on: applySyncBackupPanels(to: applySheets(to: readerEventLayer)))
            .allowsHitTesting(dialog == nil && bedsidePresentation == nil)
            .accessibilityHidden(dialog != nil || bedsidePresentation != nil)
            .overlay {
                if bedsidePresentation != nil { bedsideOverlay }
            }
            .overlay { if let dialog { dialog } }
            .focusedSceneValue(\.readerModalActive, readerHasModal)
            .readerAppearance(readerPalette)
        #if targetEnvironment(macCatalyst)
        reader
            .focusedSceneValue(\.readerCommands, readerCommands)
            .sheet(isPresented: $showChapterPicker) { if book.isInLibrary { chapterPickerSheet } }
            .sheet(isPresented: $showSleepTimer) { sleepTimerSheet }
            .modifier(SettingsPresentation(isPresented: $iosShowSettings))
        #else
        reader.modifier(SettingsPresentation(isPresented: $iosShowSettings))
        #endif
    }

    var showCustomTypographyEditorActive: Bool { showCustomTypographyEditor }

    /// A modal owns its keyboard shortcuts while it is presented.
    var readerPresentationActive: Bool {
        libraryPresentationActive || readerHasModal
    }

    private var readerHasModal: Bool { bedsidePresentation != nil || readerHasOtherModal }

    private var readerHasOtherModal: Bool {
        if showAudioImporter || offersAudiobookAfterImport || pendingAudioParts != nil || attachError != nil
            || alignmentPrompt != nil || alignment.showsProgress
            || persistError != nil || noteAnchor != nil || noteEditingExisting != nil
            || viewingNote != nil || showAnnotationsSheet || showTypographyPopover
            || showSyncBackupImporter || syncBackupError != nil || backupRestore.question != nil || iosShowSettings
            || iosShowChapterSheet || iosShowAudioSheet || showReaderOptions {
            return true
        }
        #if targetEnvironment(macCatalyst)
        return showSyncBackupExporter || showChapterPicker || showSleepTimer
        #else
        return syncBackupShare != nil || watchTransfers?.presentedBook != nil
        #endif
    }

    var canToggleReaderPlayback: Bool {
        guard audioIsThisBook, attachTask == nil else { return false }
        switch engine.state {
        case .ready, .playing, .paused: return true
        case .idle, .loading, .error: return false
        }
    }

    private var shouldOpenBedsideInTent: Bool {
        duoTentCandidate && !dismissedBedsideInTent && bedsidePresentation == nil
            && scenePhase == .active && !readerHasOtherModal && !libraryPresentationActive
            && canToggleReaderPlayback && engine.state == .playing
    }

    private var bedsideOverlay: some View {
        ReaderBedsideOverlay(
            book: book,
            palette: readerPalette,
            tracker: activeWordTracker,
            alignedPassage: bedsidePassage,
            alignedChapter: bedsideChapter,
            close: {
                if duoTentCandidate { dismissedBedsideInTent = true }
                bedsidePresentation = nil
            }
        )
    }

    private func bedsidePassage(_ active: WordAnchor) -> Text? {
        guard let segment = readerDisplaySegment(for: active.segmentId),
              let chapter = readerChapters[segment.id],
              let paragraph = chapter.paragraphIndex(for: active.wordIndex),
              let bounds = sentenceBounds(containing: active.wordIndex, in: segment) else { return nil }
        let start = chapter.paragraphStarts[paragraph]
        let words = tokenizeWords(chapter.paragraphs[paragraph])
        let first = bounds.start - start
        let activeIndex = active.wordIndex - start
        let end = bounds.end - start
        guard first >= 0, first <= activeIndex, activeIndex < end, end <= words.count else { return nil }
        let sentence = words[first..<end].joined(separator: " ")
        let prefix = words[first..<activeIndex].joined(separator: " ")
        let wordOffset = prefix.isEmpty ? 0 : prefix.count + 1
        var passage = AttributedString(sentence)
        let highlightStart = passage.characters.index(passage.startIndex, offsetBy: wordOffset)
        let highlightEnd = passage.characters.index(highlightStart, offsetBy: words[activeIndex].count)
        passage[highlightStart..<highlightEnd].backgroundColor = Color(uiColor: readerPalette.wordTint)
        if let ink = readerPalette.wordInk {
            passage[highlightStart..<highlightEnd].foregroundColor = Color(uiColor: ink)
        }
        return Text(passage)
    }

    private func bedsideChapter(_ word: WordAnchor?) -> (title: String?, progress: Double?) {
        guard let id = word?.segmentId ?? currentSegment?.id,
              let segment = readerDisplaySegment(for: id) else { return (nil, nil) }
        let progress = word.flatMap { active in
            readerChapters[id].flatMap { chapter in
                chapter.wordCount > 0 ? Double(active.wordIndex + 1) / Double(chapter.wordCount) : nil
            }
        }
        return (displayChapterLabel(for: segment), progress)
    }

    /// Layout plus the event/watcher half of the reader's modifier chain.
    /// Alerts, sheets, and the toolbar apply in `applyAlertsAndSheets` —
    /// the full chain in one expression exceeds the type-checker's budget.
    private var readerEventLayer: some View {
        // Cleanup and queued events can run after SwiftData detaches the book.
        let bookID = book.id
        return readerLayout
            .navigationTitle(book.title)
        .background {
            // Engine ticks `currentTime` at 30 Hz; isolating the read
            // here keeps it out of `ReaderView.body`, which would
            // otherwise become a dependent of `currentTime` and re-eval
            // the entire reader (breaking SwiftUI Menu state + gestures
            // during playback).
            AudioTimeWatcher(engine: engine) {
                refreshActiveWord()
            }
        }
        .onAppear {
            guard book.isInLibrary else { return }
            readerIsVisible = true
            if chromeAutoHide.open(hintAlreadyShown: readerControlsHintShown) {
                readerControlsHintShown = true
            }
            restoreChangedTextPosition()
        }
        .onChange(of: readyLibraryAudioRequest, initial: true) { _, request in
            if let request { handleLibraryAudioRequest(request) }
        }
        .onChange(of: persistedTextPosition) { _, _ in
            restoreChangedTextPosition()
        }
        .onChange(of: ChapterSelection(segmentID: selectedSegmentID, restoring: isRestoringProgress)) { before, after in
            guard before.segmentID != after.segmentID else {
                // Two reflows can return to the original chapter before
                // SwiftUI observes either selection. Still consume the token.
                if after.restoring { isRestoringProgress = false }
                return
            }
            if readingAnchor?.segmentID != selectedSegmentID {
                if !after.restoring { cancelDuoUnfold() }
                readingAnchor = nil
            }
            if scrollPosition.segmentID != selectedSegmentID { scrollPosition.reset() }
            // This handler used to live on the long-dead `pageContent` view,
            // which meant it never registered: the restore flag latched true
            // forever (permanently disabling narration-follow) and chapter
            // picks kept the previous chapter's page index, landing the
            // reader mid-chapter and persisting that corrupted position.
            if after.restoring {
                // Restore / narration-follow / cross-chapter curl set the
                // index deliberately; consume the token and keep it.
                isRestoringProgress = false
            } else {
                // User-driven chapter switch: start at the first page, and
                // back narration-follow off briefly — same contract as a
                // manual page turn, or follow would yank the user straight
                // back to the narrated chapter. Shadowing switches off too:
                // the user moved elsewhere, so a pause at the (still
                // narrating) armed sentence would read as broken playback.
                currentPageIndex = 0
                scrollFollowTarget = nil
                scrollTargetWord = nil
                followState.suspendedUntil = Date().addingTimeInterval(4)
                audio.disarmShadowing()
            }
            refreshActiveWord()
            saveReadingPosition()
        }
        .onChange(of: currentPageIndex) { _, newValue in
            let isOpeningPage = newValue == openingPageIndex
            openingPageIndex = nil
            let isReflow = readingAnchor?.pageIndex == newValue && readingAnchor?.segmentID == selectedSegmentID
            if ReaderChromeAutoHide.isTurn(
                didRestoreProgress: didRestoreProgress, isOpeningPage: isOpeningPage, isReflow: isReflow
            ) {
                readerDidTurnPage()
            }
            if isReflow {
                // A resize moved the same word to a different page. Keep the
                // saved anchor without treating this as a manual page turn.
                followState.drivenPage = nil
                saveReadingPosition()
                return
            }
            readingAnchor = nil
            if newValue == followState.drivenPage {
                // Our own narration-follow turn arriving. Consume the token so
                // a later MANUAL turn onto this same page isn't mistaken for
                // follow and left unsuspended.
                followState.drivenPage = nil
            } else {
                cancelDuoUnfold()
                // A turn we didn't drive — the user flipped the page. Back off
                // narration-follow briefly so we don't yank them back.
                followState.suspendedUntil = Date().addingTimeInterval(4)
            }
            saveReadingPosition()
        }
        .onChange(of: alignment.fileChangeRevision(for: bookID)) { _, revision in
            backupFileRevisionChanged(revision)
        }
        .onChange(of: readerConfigurationKey) { _, _ in
            // The adaptive viewport delivers its configuration and measured slot together.
            if let readerSlot, readerSlot.duoPreferences == nil { updateReaderGeometry(readerSlot) }
        }
        .onChange(of: duoTentCandidate) { _, isTent in
            if !isTent {
                dismissedBedsideInTent = false
                if bedsidePresentation == .tent { bedsidePresentation = nil }
            }
        }
        .onChange(of: shouldOpenBedsideInTent, initial: true) { _, shouldOpen in
            if shouldOpen { bedsidePresentation = .tent }
        }
        .onChange(of: audioIsThisBook) { _, loaded in
            if !loaded { bedsidePresentation = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveReadingPosition() }
        }
        .onChange(of: voiceOverEnabled, initial: true) { _, enabled in
            if enabled { iosChromeHidden = false }
        }
        .onChange(of: alignment.partialRevision) { _, _ in
            // A partial map landed for the running job. Swap it in (only
            // when the job is THIS book's) so read-along and tap-to-play go
            // live in already-transcribed chapters mid-alignment.
            guard alignmentRunning, let partial = alignment.partialMap else { return }
            let fileRevision = alignment.fileChangeRevision(for: bookID)
            Task {
                guard alignmentRunning, fileRevision == alignment.fileChangeRevision(for: bookID) else { return }
                await applyAlignmentMap(partial, fileRevision: fileRevision)
            }
        }
        .onDisappear {
            paginationTask?.cancel()
            cancelDuoUnfold()
            scrollSaveTask?.cancel()
            saveReadingPosition()
            readerIsVisible = false
            backupRestore.dismiss(host: backupRestoreHost)
            syncBackupWorkingMessage = nil
            if audioIsThisBook { audio.checkpointPlayingProgress() }
            #if targetEnvironment(macCatalyst)
            audiobookHandoff?.setReaderModal(false, for: bookID)
            #endif
            // The engine is shared and app-owned now: leave playback running
            // so it continues in the library (the mini-player + lock screen
            // drive it). No pause-on-pop.
        }
        .task(id: bookID) {
            await loadEverything()
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: readerHasModal, initial: true) { _, active in
            audiobookHandoff?.setReaderModal(active, for: bookID)
        }
        .onChange(of: readyIncomingAudiobook?.id, initial: true) { _, id in
            if let id { receiveIncomingAudiobook(id: id) }
        }
        #endif
        #if targetEnvironment(macCatalyst)
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: audioContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleAudioPicked(result)
        }
        #else
        .background {
            ReaderFileImporter(
                isPresented: $showAudioImporter, contentTypes: audioContentTypes,
                allowsMultipleSelection: true, palette: readerPalette
            ) { urls in
                handleAudioPicked(.success(urls))
            }
        }
        #endif
    }

    private var readyLibraryAudioRequest: ReaderAudioRequest? {
        guard readerIsVisible, !loadingSegments, !readerPresentationActive,
              libraryAudioRequest?.bookID == book.id else { return nil }
        return libraryAudioRequest
    }

    private func handleLibraryAudioRequest(_ request: ReaderAudioRequest) {
        guard book.isInLibrary else { return }
        libraryAudioRequest = nil
        guard book.audiobookFileURL == nil else { return }
        switch request.action {
        case .chooseFile:
            chooseAudiobookFile()
        case .offer:
            let key = ReaderAudioRequest.offeredKey(for: book.id)
            guard !UserDefaults.standard.bool(forKey: key) else { return }
            UserDefaults.standard.set(true, forKey: key)
            offersAudiobookAfterImport = true
        }
    }

    /// The file picker only opens when the attach can start; otherwise the
    /// pick would fail after the user chose a file.
    private func chooseAudiobookFile() {
        guard book.isInLibrary else { return }
        if alignment.canBeginBookFileOperation(for: book.id) {
            showAudioImporter = true
        } else {
            showSeekNotice("Wait for this book’s current audio or sync operation to finish.")
        }
    }

    private var readerDialog: ReaderDialog? {
        if offersAudiobookAfterImport {
            return ReaderDialog(
                title: "Add the audiobook for this book?", message: "", palette: readerPalette,
                confirmTitle: "Choose File", cancelTitle: "Later",
                onConfirm: {
                    offersAudiobookAfterImport = false
                    chooseAudiobookFile()
                },
                onCancel: { offersAudiobookAfterImport = false }
            )
        }
        if let attachError {
            return ReaderDialog(title: "Audio attach failed", message: attachError, palette: readerPalette) {
                self.attachError = nil
            }
        }
        if let parts = pendingAudioParts {
            let list = parts.enumerated()
                .map { "\($0.offset + 1). \($0.element.lastPathComponent)" }
                .joined(separator: "\n")
            return ReaderDialog(
                title: "Stitch \(parts.count) files into one audiobook?", message: list, palette: readerPalette,
                confirmTitle: "Stitch in this order", cancelTitle: "Cancel",
                onConfirm: {
                    pendingAudioParts = nil
                    attachAudio(parts)
                },
                onCancel: { pendingAudioParts = nil }
            )
        }
        if let prompt = alignmentPrompt {
            return ReaderDialog(
                title: prompt.title, message: prompt.message, palette: readerPalette,
                confirmTitle: prompt.confirmTitle, cancelTitle: prompt.cancelTitle,
                onConfirm: {
                    alignmentPrompt = nil
                    startAlignment(using: prompt.choice, allowOtherTranscriptModels: prompt.allowOtherTranscriptModels)
                },
                onCancel: { alignmentPrompt = nil }
            )
        }
        if let persistError {
            return ReaderDialog(title: "Couldn't save", message: persistError, palette: readerPalette) {
                self.persistError = nil
            }
        }
        if let syncBackupError {
            return ReaderDialog(title: "Sync backup failed", message: syncBackupError, palette: readerPalette) {
                self.syncBackupError = nil
            }
        }
        if let question = backupRestore.question {
            return ReaderDialog(
                title: question.title, message: "", palette: readerPalette,
                confirmTitle: "Go There", cancelTitle: "Stay Here",
                onConfirm: { goToBackupPlace(question) },
                onCancel: dismissBackupQuestion
            )
        }
        return nil
    }

    private func applySheets(to content: some View) -> some View {
        content
        .sheet(isPresented: Binding(
            get: { noteAnchor != nil },
            set: { if !$0 { clearNoteEditor() } }
        )) {
            noteEditorSheet
        }
        .sheet(item: $viewingNote, onDismiss: clearNoteEditor) { annotation in
            if noteEditingExisting != nil {
                noteEditorSheet
            } else {
                noteViewSheet(for: annotation)
            }
        }
        .sheet(isPresented: $showAnnotationsSheet) {
            AnnotationsListSheet(
                book: book,
                segments: segments,
                palette: readerPalette,
                onJump: { annotation in
                    jump(to: annotation)
                    showAnnotationsSheet = false
                },
                onImported: { annotationRevision &+= 1 },
                onDismiss: { showAnnotationsSheet = false }
            )
        }
    }

    private func presentPhoneTypography(on content: some View) -> some View {
        content.sheet(isPresented: typographyBinding(forPopover: false), onDismiss: returnTypographyFocus) {
            let compactDetent = ReaderTypographySheet.compactDetent
            ReaderTypographySheet(preferences: readerPreferences, showCustomTheme: $showCustomTypographyEditor)
                .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [compactDetent, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: compactDetent))
                .presentationDragIndicator(.visible)
        }
    }

    private func typographyBinding(forPopover: Bool) -> Binding<Bool> {
        Binding(
            get: { showTypographyPopover && readerUsesRail == forPopover },
            set: { showing in
                if readerUsesRail == forPopover { showTypographyPopover = showing }
            }
        )
    }

    var typographyButton: some View {
        Button(action: openTypography) {
            Image(systemName: "textformat.size")
        }
        .focused($typographyFocused)
        .accessibilityLabel("Reading settings")
        .accessibilityIdentifier("reader.settings.open")
        .help("Reading settings")
    }

    // A separate transparent popover anchor creates a silent VoiceOver stop.
    func typographyPopover(on button: some View, maxHeight: CGFloat?, maxWidth: CGFloat?) -> some View {
        button
            .popover(isPresented: typographyBinding(forPopover: true), arrowEdge: .top) {
                let preferredHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 580 : 374
                let height = min(preferredHeight, maxHeight ?? preferredHeight)
                let width = min(392, maxWidth ?? 392)
                ReaderTypographySheet(preferences: readerPreferences, showCustomTheme: $showCustomTypographyEditor)
                    .frame(idealWidth: width, maxWidth: width, idealHeight: height, maxHeight: height)
                    #if targetEnvironment(macCatalyst)
                    .overlay {
                        // Follows the popover's own corners, which clip a tighter radius.
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(readerPalette.ink.opacity(0.28))
                            .padding(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    #endif
                    .presentationCompactAdaptation(.popover)
                    .onDisappear(perform: returnTypographyFocus)
            }
            #if targetEnvironment(macCatalyst)
            .onGeometryChange(for: Bool.self) { $0.size.width > 0 && $0.size.height > 0 } action: { anchorIsReady in
                guard anchorIsReady, opensTypographyWhenAnchorIsReady else { return }
                opensTypographyWhenAnchorIsReady = false
                if !readerPresentationActive { openTypography() }
            }
            #endif
    }

    private func openTypography() {
        typographyFocused = false
        iosChromeHidden = false
        showTypographyPopover = true
    }

    private func returnTypographyFocus() {
        showCustomTypographyEditor = false
        typographyFocused = true
    }

    func dismissTypographyLevel() {
        if showCustomTypographyEditor {
            showCustomTypographyEditor = false
        } else {
            showTypographyPopover = false
        }
    }

    func toggleReaderChrome() {
        guard !readerPresentationActive else { return }
        iosChromeHidden.toggle()
        #if targetEnvironment(macCatalyst)
        if iosChromeHidden { opensTypographyWhenAnchorIsReady = false }
        #endif
    }

    func tapReaderPage() {
        guard !readerPresentationActive else { return }
        if chromeAutoHide.showsHint { chromeAutoHide.tappedMiddle() }
        toggleReaderChrome()
    }

    /// A page turn of any kind, or a quarter screen of scrolling.
    func readerDidTurnPage() {
        var next = chromeAutoHide
        let hides = next.moved(assistiveTechnology: voiceOverEnabled || UIAccessibility.isSwitchControlRunning)
        // Scrolling calls this per frame once past a quarter screen.
        if next != chromeAutoHide { chromeAutoHide = next }
        guard hides else { return }
        iosChromeHidden = true
        #if targetEnvironment(macCatalyst)
        opensTypographyWhenAnchorIsReady = false
        #endif
    }

    private func switchPageTurnMode() {
        readerPreferences.scroll.toggle()
    }

    #if targetEnvironment(macCatalyst)
    private func openTypographyFromMenu() {
        if iosChromeHidden {
            // In immersive mode SwiftUI needs to lay out the newly inserted popover anchor.
            opensTypographyWhenAnchorIsReady = true
            iosChromeHidden = false
        } else if !opensTypographyWhenAnchorIsReady {
            openTypography()
        }
    }

    private var readerCommands: ReaderCommands {
        var commands = ReaderCommands(title: book.title, isPlaying: audioIsThisBook && engine.state == .playing)
        guard !readerPresentationActive else { return commands }

        let hasText = !loadingSegments && loadError == nil && !segments.isEmpty
        if alignment.canBeginBookFileOperation(for: book.id) {
            commands.attachAudiobook = { showAudioImporter = true }
            if hasText && book.alignmentMapURL != nil {
                commands.exportSyncBackup = exportSyncBackup
            }
            if hasText && book.audiobookFileURL != nil {
                commands.importSyncBackup = { showSyncBackupImporter = true }
            }
        }
        if hasText {
            commands.goToChapter = { showChapterPicker = true }
            commands.cyclePageTurn = switchPageTurnMode
            commands.openTypography = openTypographyFromMenu
            commands.toggleControls = toggleReaderChrome
            commands.showBookmarks = { showBookmarks(canExpandRail: macReaderCommandLayout.canExpandRail) }
            if readerPreferences.size < 32 {
                commands.increaseTextSize = { readerPreferences.size += 1 }
            }
            if readerPreferences.size > 14 {
                commands.decreaseTextSize = { readerPreferences.size -= 1 }
            }
        }
        if canToggleReaderPlayback {
            commands.togglePlayback = {
                if !readerPresentationActive, canToggleReaderPlayback { audio.toggleReaderPlayback() }
            }
            commands.skipBack = { audio.skipReaderPlayback(seconds: -15) }
            commands.skipForward = { audio.skipReaderPlayback(seconds: 15) }
            if let rate = AudioCoordinator.playbackRates.first(where: { $0 > engine.rate }) {
                commands.faster = { audio.setPlaybackRate(rate) }
            }
            if let rate = AudioCoordinator.playbackRates.last(where: { $0 < engine.rate }) {
                commands.slower = { audio.setPlaybackRate(rate) }
            }
            commands.sleepTimer = { showSleepTimer = true }
            if alignmentMap != nil { commands.cycleReadAlong = cycleReadAlongMode }
        }
        return commands
    }

    private func cycleReadAlongMode() {
        switch readAlongMode {
        case .off: readAlongModeRaw = ReadAlongMode.word.rawValue
        case .word: readAlongModeRaw = ReadAlongMode.sentence.rawValue
        case .sentence: readAlongModeRaw = ReadAlongMode.off.rawValue
        }
    }

    private var chapterPickerSheet: some View {
        NavigationStack {
            chaptersTab(onNavigate: { showChapterPicker = false })
                .background(readerPalette.paper)
                .navigationTitle("Go to Chapter")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showChapterPicker = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        .frame(minWidth: 420, minHeight: 380)
        .readerAppearance(readerPalette)
        .presentationBackground(readerPalette.paper)
    }

    private var sleepTimerSheet: some View {
        NavigationStack {
            List {
                ReaderSleepTimerActions(
                    engine: engine,
                    chapterEndTime: { currentChapterEndSeconds() },
                    onPick: { showSleepTimer = false }
                )
                .listRowBackground(readerPalette.chrome)
                .listRowSeparatorTint(readerPalette.line)
            }
            .scrollContentBackground(.hidden)
            .background(readerPalette.paper)
            .navigationTitle("Sleep Timer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showSleepTimer = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(minWidth: 320, minHeight: 350)
        .readerAppearance(readerPalette)
        .presentationBackground(readerPalette.paper)
    }
    #endif

    // MARK: - Annotation helpers

    /// Every annotation/progress write funnels through here. Saving with
    /// `try?` meant a failing store silently discarded highlights, notes,
    /// and positions while the UI confirmed them. One alert per failure
    /// episode (`persistError` holds until dismissed).
    func saveOrReport() {
        do {
            try modelContext.save()
        } catch {
            if persistError == nil {
                persistError = error.localizedDescription
            }
        }
    }

    /// Jump the reader to an annotation's paragraph — chapter AND position.
    /// Setting only the chapter landed cross-chapter jumps on page 0 and made
    /// same-chapter jumps a silent no-op (the sheet just closed).
    func jump(to annotation: Annotation) {
        guard let loc = annotation.paragraphLocation,
              let segment = segments.first(where: { $0.id == loc.segmentID }) else { return }
        cancelDuoUnfold()
        let layout = wordLayout(for: segment)
        if loc.segmentID != selectedSegmentID {
            // Suppress the chapter-change page reset for the same reason
            // restoreProgress does: we're about to set the page deliberately.
            isRestoringProgress = true
            selectedSegmentID = loc.segmentID
        }
        if paginated {
            if let word = layout.firstWord(ofParagraph: loc.paragraphIndex),
               let page = layout.pageIndex(forWord: word) {
                currentPageIndex = page
            } else {
                currentPageIndex = 0
            }
        } else {
            scrollTargetWord = layout.firstWord(ofParagraph: loc.paragraphIndex)
        }
    }

    /// Annotations that should render on a given paragraph. Includes both
    /// paragraph-level (`<seg>#p<n>`) and word-level (`<seg>#p<n>w<m>`)
    /// rows — `ParagraphRow` reads both and renders them differently
    /// (a pill behind the whole paragraph vs. a tint behind a single word).
    func annotations(forSegment segmentID: String, paragraph: Int) -> [Annotation] {
        let paragraphLocator = Annotation.locator(segmentID: segmentID, paragraphIndex: paragraph)
        let wordPrefix = paragraphLocator + "w"
        return book.annotations.filter {
            $0.cfiStart == paragraphLocator || $0.cfiStart.hasPrefix(wordPrefix)
        }
    }

    func toggleHighlight(segmentID: String, paragraphIndex: Int, color: AnnotationColor) {
        guard book.isInLibrary else { return }
        let locator = Annotation.locator(segmentID: segmentID, paragraphIndex: paragraphIndex)
        if let existing = book.annotations.first(where: { $0.cfiStart == locator && $0.kind == .highlight }) {
            if existing.color == color {
                modelContext.delete(existing)
            } else {
                existing.editColor(color)
            }
        } else {
            let annotation = Annotation(
                book: book,
                cfiStart: locator,
                cfiEnd: locator,
                kind: .highlight,
                color: color
            )
            insertAnnotation(annotation)
        }
        saveOrReport()
        annotationRevision &+= 1
    }

    func toggleBookmark(segmentID: String, paragraphIndex: Int) {
        guard book.isInLibrary else { return }
        let locator = Annotation.locator(segmentID: segmentID, paragraphIndex: paragraphIndex)
        Annotation.toggleBookmark(in: book.annotations, at: locator, delete: { modelContext.delete($0) }) {
            insertAnnotation(Annotation(book: book, cfiStart: locator, cfiEnd: locator, kind: .bookmark))
        }
        saveOrReport()
        annotationRevision &+= 1
    }

    func bookmarkPage(adaptiveSinglePage: Bool) -> ReaderBookmarkPage? {
        guard !loadingSegments, loadError == nil, let segmentID = currentSegment?.id else { return nil }
        if !paginated { return scrollPosition.bookmarkPage(for: segmentID) }

        let current = flatGlobalIndex(segmentID: segmentID, pageIdx: currentPageIndex)
        let indices = ReaderBookmarkPage.visiblePageIndices(
            current: current, pageCount: flatTotalPages,
            spreadPairing: flatBoundariesUseSpread ? readerPagePairing : nil, adaptiveSinglePage: adaptiveSinglePage
        )
        let leaves = indices.compactMap { index -> (segmentID: String, page: PageContent)? in
            guard let location = flatSegmentAndPage(forGlobalIndex: index),
                  let pages = readerPages[location.segmentID], pages.indices.contains(location.pageIdx) else { return nil }
            return (location.segmentID, pages[location.pageIdx])
        }
        return ReaderBookmarkPage(leaves: leaves)
    }

    func togglePageBookmark(on page: ReaderBookmarkPage) {
        guard book.isInLibrary, !followState.isTurningLeaf, let locator = page.firstLocator else { return }
        let removed = page.removeBookmarks(in: book.annotations) { modelContext.delete($0) }
        if !removed {
            insertAnnotation(Annotation(book: book, cfiStart: locator, cfiEnd: locator, kind: .bookmark))
        }
        saveOrReport()
        annotationRevision &+= 1
    }

    func bookmarkCurrentPage(adaptiveSinglePage: Bool) {
        if let page = bookmarkPage(adaptiveSinglePage: adaptiveSinglePage) { togglePageBookmark(on: page) }
    }

    func showBookmarks(canExpandRail: Bool) {
        sidebarTab = .bookmarks
        if canExpandRail {
            iosChromeHidden = false
            iosSidebarVisible = true
        } else {
            iosShowChapterSheet = true
        }
    }

    /// Insert an annotation and make sure it's reflected in
    /// `book.annotations` immediately. Setting `annotation.book = book` in
    /// the init is supposed to maintain the inverse relationship, but on
    /// iOS 17 SwiftData doesn't always push the new object into the
    /// parent's collection until the next change-tracking cycle. The
    /// explicit append guarantees the next `book.annotations` read — which
    /// drives the page's `highlightBackground` and margin glyphs — sees
    /// the new annotation right away.
    private func insertAnnotation(_ annotation: Annotation) {
        modelContext.insert(annotation)
        if !book.annotations.contains(where: { $0.id == annotation.id }) {
            book.annotations.append(annotation)
        }
    }

    /// Tap → toggle a word-level highlight (amber by default). Drag/paint
    /// goes through `paintWordHighlight`, which only adds.
    func toggleWordHighlight(segmentID: String, paragraphIndex: Int, wordIndex: Int) {
        guard book.isInLibrary else { return }
        if let existing = Annotation.wordHighlights(
            in: book.annotations, segmentID: segmentID, paragraphIndex: paragraphIndex
        )[wordIndex] {
            modelContext.delete(existing)
        } else {
            let locator = Annotation.locator(
                segmentID: segmentID,
                paragraphIndex: paragraphIndex,
                wordIndex: wordIndex
            )
            insertAnnotation(Annotation(
                book: book,
                cfiStart: locator,
                cfiEnd: locator,
                kind: .highlight,
                color: AppSettings.defaultHighlightColor()
            ))
        }
        saveOrReport()
        annotationRevision &+= 1
    }

    /// Drag-paint: insert a word highlight if absent; no-op if it already
    /// exists. Toggling mid-drag would erase highlights as the finger crossed
    /// them, which reads as a glitch.
    func paintWordHighlight(segmentID: String, paragraphIndex: Int, wordIndex: Int) {
        guard book.isInLibrary else { return }
        if Annotation.wordHighlights(
            in: book.annotations, segmentID: segmentID, paragraphIndex: paragraphIndex
        )[wordIndex] != nil {
            return
        }
        let locator = Annotation.locator(
            segmentID: segmentID,
            paragraphIndex: paragraphIndex,
            wordIndex: wordIndex
        )
        insertAnnotation(Annotation(
            book: book,
            cfiStart: locator,
            cfiEnd: locator,
            kind: .highlight,
            color: AppSettings.defaultHighlightColor()
        ))
        saveOrReport()
        // No annotationRevision bump here: paint fires mid-drag, and the
        // bump re-identifies the page-curl container, destroying the text
        // view under the user's finger. The row's `onPaintEnded` bumps once
        // when the gesture finishes; live feedback during the drag comes
        // from the text view's transient tint.
    }

    func saveNote() {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer {
            if noteEditingExisting != nil { viewingNote = nil }
            clearNoteEditor()
        }
        guard book.isInLibrary else { return }
        if let existing = noteEditingExisting {
            if trimmed.isEmpty {
                modelContext.delete(existing)
            } else {
                existing.editNote(trimmed)
            }
        } else if let anchor = noteAnchor, !trimmed.isEmpty {
            let locator = Annotation.locator(segmentID: anchor.segmentID, paragraphIndex: anchor.paragraphIndex)
            let annotation = Annotation(
                book: book,
                cfiStart: locator,
                cfiEnd: locator,
                kind: .note,
                note: trimmed
            )
            insertAnnotation(annotation)
        }
        saveOrReport()
        annotationRevision &+= 1
    }

    private func clearNoteEditor() {
        noteAnchor = nil
        noteEditingExisting = nil
        noteText = ""
    }

    private var noteEditorSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(noteEditingExisting == nil ? "Add Note" : "Edit Note")
                .font(.system(.title2, design: .serif))
                .accessibilityAddTraits(.isHeader)
            TextField(
                "Your note", text: $noteText,
                prompt: Text("Your note").foregroundStyle(readerPalette.muted), axis: .vertical
            )
                .lineLimit(3...6)
                .padding(12)
                .background(readerPalette.chrome, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(readerPalette.line) }
            HStack {
                Button("Cancel") {
                    if noteEditingExisting != nil { viewingNote = nil }
                    clearNoteEditor()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(action: saveNote) {
                    Text("Save")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .foregroundStyle(readerPalette.onAccent)
                        .background(readerPalette.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(24)
        .frame(idealWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(readerPalette.paper)
        .presentationDetents([.medium, .large])
        .presentationBackground(readerPalette.paper)
        .readerAppearance(readerPalette)
    }

    @ViewBuilder
    func noteViewSheet(for annotation: Annotation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Note")
                .font(.system(.title3, design: .serif))
                .foregroundStyle(readerPalette.ink)
            Text(annotation.note)
                .font(.system(size: 15, design: .serif))
                .foregroundStyle(readerPalette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack {
                Button("Edit") {
                    noteEditingExisting = annotation
                    noteText = annotation.note
                }
                Button(role: .destructive) {
                    modelContext.delete(annotation)
                    saveOrReport()
                    annotationRevision &+= 1
                    viewingNote = nil
                } label: {
                    Text("Delete")
                }
                Spacer()
                Button("Close") {
                    viewingNote = nil
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(idealWidth: 360, minHeight: 200)
        .background(readerPalette.paper)
    }

    // MARK: - Layout

    var readerLayout: some View {
        iosReaderLayout
    }

    // MARK: - Sidebar

    var chapterList: some View {
        VStack(spacing: 0) {
            sidebarHeader
            Divider().background(readerPalette.line)
            sidebarTabBar
            Divider().background(readerPalette.line)
            sidebarTabContent()
            Divider().background(readerPalette.line)
            sidebarFooter
        }
        .background(readerPalette.paper)
    }

    var sidebarHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(book.title)
                .font(.system(size: 15, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(readerPalette.ink)
                .lineLimit(2)
            Text(book.author)
                .font(.system(size: 12, design: .serif))
                .italic()
                .foregroundStyle(readerPalette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    var sidebarTabBar: some View {
        HStack(spacing: 4) {
            ForEach(SidebarTab.allCases, id: \.self) { tab in
                Button {
                    sidebarTab = tab
                } label: {
                    Text(tab.rawValue.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(sidebarTab == tab ? readerPalette.ink : readerPalette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(sidebarTab == tab ? readerPalette.accent : Color.clear)
                                .frame(height: 2)
                                .offset(y: 1)
                        }
                        .contentShape(Rectangle())
                }
                .readerButtonStyle(ink: readerPalette.ink)
            }
        }
        .padding(.horizontal, 14)
    }

    /// `onNavigate` fires after a row navigates the reader. The phone drawer
    /// passes a dismiss closure so a USER tap closes the sheet; the iPad /
    /// macOS persistent sidebar passes nil. This is provenance-based on
    /// purpose: the old `.onChange(of: selectedSegmentID)` dismissal also
    /// fired on narration-follow chapter crosses, closing the contents sheet
    /// under the reader's finger.
    @ViewBuilder
    func sidebarTabContent(onNavigate: (() -> Void)? = nil) -> some View {
        switch sidebarTab {
        case .chapters: chaptersTab(onNavigate: onNavigate)
        case .bookmarks: bookmarksTab(onNavigate: onNavigate)
        case .highlights:
            annotationListTab(kind: .highlight, emptyIcon: "highlighter", emptyText: "No highlights yet", onNavigate: onNavigate)
        case .notes: notesTab(onNavigate: onNavigate)
        }
    }

    func chaptersTab(onNavigate: (() -> Void)?) -> some View {
        ReaderFollowingSidebar(
            bookID: book.id, tracker: activeWordTracker, selection: selectedSegmentID,
            narratedTarget: { $0.segmentId }
        ) { narrated in
            LazyVStack(alignment: .leading, spacing: 2) {
                if let cover = leadingCoverSegment {
                    chapterRow(segment: cover, index: -1, onNavigate: onNavigate)
                        .id(cover.id)
                }
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                    chapterRow(segment: segment, index: index, isNarrating: narrated == segment.id, onNavigate: onNavigate)
                        .id(segment.id)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    func chapterRow(
        segment: TextSegment, index: Int, isNarrating: Bool = false, onNavigate: (() -> Void)? = nil
    ) -> some View {
        let isSelected = selectedSegmentID == segment.id
        let emphasized = isSelected || isNarrating
        return Button {
            if !isSelected { cancelDuoUnfold() }
            selectedSegmentID = segment.id
            onNavigate?()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text(index < 0 ? "" : romanNumeral(index + 1))
                    .font(.system(size: 11))
                    .foregroundStyle(readerPalette.muted)
                    .frame(width: 24, alignment: .trailing)
                Text(chapterTitle(segment, index: index))
                    .font(.system(size: 13))
                    .fontWeight(emphasized ? .semibold : .regular)
                    .foregroundStyle(readerPalette.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if roughSegments.contains(segment.id) {
                    Circle()
                        .fill(readerPalette.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("Rough audio sync in this chapter")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background {
                if emphasized {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(readerPalette.accent.opacity(0.10))
                }
            }
            .overlay(alignment: .leading) {
                if emphasized {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(readerPalette.accent)
                        .frame(width: 2.5, height: 16)
                        .padding(.leading, 1)
                }
            }
            .contentShape(Rectangle())
        }
        .readerButtonStyle(ink: readerPalette.ink)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isNarrating ? "Narrating" : "")
        .accessibilityIdentifier("reader.chapter.\(index)")
    }

    func bookmarksTab(onNavigate: (() -> Void)?) -> some View {
        #if targetEnvironment(macCatalyst)
        let hint: LocalizedStringKey = "Use the bookmark button in the toolbar or click the ⋯ beside a paragraph."
        #else
        let hint: LocalizedStringKey = "Tap the bookmark button in the toolbar or press and hold a paragraph."
        #endif
        return annotationListTab(
            kind: .bookmark,
            emptyIcon: "bookmark",
            emptyText: "No bookmarks yet",
            emptyHint: hint,
            onNavigate: onNavigate
        )
    }

    func notesTab(onNavigate: (() -> Void)?) -> some View {
        #if targetEnvironment(macCatalyst)
        let hint: LocalizedStringKey = "Click the ⋯ beside a paragraph, then choose Add Note."
        #else
        let hint: LocalizedStringKey = "Press and hold a paragraph, then choose Add Note."
        #endif
        return annotationListTab(
            kind: .note,
            emptyIcon: "text.bubble",
            emptyText: "No notes yet",
            emptyHint: hint,
            onNavigate: onNavigate
        )
    }

    func annotationListTab(
        kind: AnnotationKind, emptyIcon: String, emptyText: String, emptyHint: LocalizedStringKey? = nil,
        onNavigate: (() -> Void)? = nil
    ) -> some View {
        _ = annotationRevision
        let items = sortedAnnotationsForSidebar(kind: kind)
        let byChapter = Dictionary(grouping: items) { $0.paragraphLocation?.segmentID }
            .mapValues { chapter in
                chapter.sorted {
                    ($0.paragraphLocation?.paragraphIndex ?? 0, $0.wordLocation?.wordIndex ?? 0)
                        < ($1.paragraphLocation?.paragraphIndex ?? 0, $1.wordLocation?.wordIndex ?? 0)
                }
            }
        return Group {
            if items.isEmpty {
                emptySidebarState(icon: emptyIcon, text: emptyText, hint: emptyHint)
            } else {
                ReaderFollowingSidebar(
                    bookID: book.id, tracker: activeWordTracker, selection: nil as UUID?,
                    narratedTarget: { word -> UUID? in
                        guard let chapter = readerChapters[word.segmentId],
                              let paragraph = chapter.paragraphIndex(for: word.wordIndex) else { return nil }
                        guard let matches = byChapter[word.segmentId] else { return nil }
                        let wordInParagraph = word.wordIndex - chapter.paragraphStarts[paragraph]
                        return matches.last {
                            ($0.paragraphLocation?.paragraphIndex ?? 0, $0.wordLocation?.wordIndex ?? 0)
                                <= (paragraph, wordInParagraph)
                        }?.id
                    }
                ) { narrated in
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { annotation in
                            sidebarAnnotationRow(annotation, isNarrated: narrated == annotation.id, onNavigate: onNavigate)
                                .id(annotation.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    func emptySidebarState(icon: String, text: String, hint: LocalizedStringKey?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(readerPalette.muted)
            Text(text)
                .font(.system(size: 12, design: .serif))
                .foregroundStyle(readerPalette.muted)
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(readerPalette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 60)
    }

    func sidebarAnnotationRow(
        _ annotation: Annotation, isNarrated: Bool = false, onNavigate: (() -> Void)? = nil
    ) -> some View {
        Button {
            // Route through `jump(to:)` so the tap lands on the annotation's
            // paragraph, not page 0 of its chapter (the same fix the
            // all-annotations sheet got).
            jump(to: annotation)
            onNavigate?()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                if annotation.kind == .bookmark {
                    ReaderBookmarkRibbon(style: readerPalette.bookmark)
                        .frame(width: 8, height: 13)
                        .padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(sidebarAnnotationChapterLabel(annotation))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .textCase(.uppercase)
                        .foregroundStyle(readerPalette.muted)
                    Text(sidebarAnnotationSnippet(annotation))
                        .font(.system(size: 12, design: .serif))
                        .foregroundStyle(readerPalette.ink)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isNarrated ? readerPalette.accent.opacity(0.10) : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .readerButtonStyle(ink: readerPalette.ink)
        #if targetEnvironment(macCatalyst)
        .contextMenu {
            Button("Go to Passage") { jump(to: annotation) }
            if annotation.kind == .note {
                Button("View Note") { viewingNote = annotation }
            }
        }
        #endif
    }

    func sortedAnnotationsForSidebar(kind: AnnotationKind) -> [Annotation] {
        let segmentOrder = Dictionary(segments.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return book.annotations
            .filter { $0.kind == kind }
            .sorted { a, b in
                let aLoc = a.paragraphLocation
                let bLoc = b.paragraphLocation
                let aOrder = aLoc.flatMap { segmentOrder[$0.segmentID] } ?? Int.max
                let bOrder = bLoc.flatMap { segmentOrder[$0.segmentID] } ?? Int.max
                if aOrder != bOrder { return aOrder < bOrder }
                return (aLoc?.paragraphIndex ?? 0) < (bLoc?.paragraphIndex ?? 0)
            }
    }

    func sidebarAnnotationChapterLabel(_ annotation: Annotation) -> String {
        guard let loc = annotation.paragraphLocation,
              let idx = segments.firstIndex(where: { $0.id == loc.segmentID }) else {
            return "Unknown"
        }
        return "Chapter \(idx + 1) · ¶\(loc.paragraphIndex + 1)"
    }

    func sidebarAnnotationSnippet(_ annotation: Annotation) -> String {
        if annotation.kind == .note, !annotation.note.isEmpty {
            return annotation.note
        }
        guard let loc = annotation.paragraphLocation,
              let segment = segments.first(where: { $0.id == loc.segmentID }) else {
            return "—"
        }
        let paras = paragraphs(of: segment.text)
        guard loc.paragraphIndex < paras.count else { return "—" }
        return paras[loc.paragraphIndex]
    }

    var sidebarFooter: some View {
        HStack {
            Text(sidebarFooterLeft)
            Spacer()
            Text(sidebarFooterRight)
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(readerPalette.muted)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    var sidebarFooterLeft: String {
        guard !segments.isEmpty else { return "—" }
        guard let segmentIndex = selectedSegmentID
            .flatMap({ id in segments.firstIndex(where: { $0.id == id }) }) else {
            return "chapter — of \(segments.count)"
        }
        return "chapter \(segmentIndex + 1) of \(segments.count)"
    }

    var sidebarFooterRight: String {
        guard !segments.isEmpty,
              let segmentIndex = selectedSegmentID
                .flatMap({ id in segments.firstIndex(where: { $0.id == id }) }) else {
            return ""
        }
        // Page-accurate percent when paginated (same flat sequence as the
        // "X of Y" footer); chapter-granular fallback for scroll mode,
        // where the page index means nothing.
        if paginated, flatTotalPages > 0, let id = selectedSegmentID {
            let global = flatGlobalIndex(segmentID: id, pageIdx: currentPageIndex)
            return "\(Int((Double(global + 1) / Double(flatTotalPages)) * 100))%"
        }
        let percent = Int((Double(segmentIndex + 1) / Double(segments.count)) * 100)
        return "\(percent)%"
    }

    func romanNumeral(_ n: Int) -> String {
        let pairs: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ]
        var num = n
        var result = ""
        for (value, numeral) in pairs {
            while num >= value {
                result += numeral
                num -= value
            }
        }
        return result
    }

    // MARK: - Page

    @ViewBuilder
    func scrollView(segment: TextSegment, bookmarkInsets: EdgeInsets) -> some View {
        if let chapter = readerChapters[segment.id], let geometry = readerGeometry {
            ScrollViewReader { proxy in
                ScrollView {
                    if chapter.isCover, let cover = readerCoverImage {
                        fittedReaderCover(cover)
                            .frame(maxWidth: geometry.columnWidth, maxHeight: geometry.area.height)
                            .frame(maxWidth: .infinity)
                            .onTapGesture(perform: tapReaderPage)
                            .background { readerScrollTopMarker() }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0)
                                .background { readerScrollTopMarker(padding: geometry.verticalPadding) }
                            chapterOpening(chapter, geometry: geometry)
                                .id("chapter-opening")
                            LazyVStack(alignment: .leading, spacing: geometry.typography.paragraphSpacing) {
                                ForEach(chapter.paragraphs.indices, id: \.self) { index in
                                    let text = chapter.paragraphs[index]
                                    readerParagraph(text, index: index, segment: segment, chapter: chapter, geometry: geometry)
                                        .background {
                                            GeometryReader { row in
                                                Color.clear.preference(
                                                    key: ReaderScrollRowsKey.self,
                                                    value: [index: row.frame(in: .named("reader-scroll"))]
                                                )
                                            }
                                        }
                                        .overlay(alignment: .topLeading) {
                                            if let target = scrollFollowTarget, target.segmentID == segment.id,
                                               target.paragraph == index {
                                                Color.clear.frame(width: 1, height: 1)
                                                    .id(target)
                                                    .padding(.top, target.lineOffset)
                                                    .allowsHitTesting(false)
                                                    .task(id: target) {
                                                        // The marker now exists even when the row was originally lazy.
                                                        await Task.yield()
                                                        guard !Task.isCancelled, !followState.isRestoringBackup, scrollFollowTarget == target,
                                                              scrollTargetWord == nil else { return }
                                                        let height = scrollPosition.viewportHeight
                                                        let center = max(0, (height - geometry.audioClearance) / 2)
                                                        withAnimation(.easeInOut(duration: 0.35)) {
                                                            proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: center / max(1, height)))
                                                        }
                                                    }
                                            }
                                            if let target = scrollTargetWord,
                                               chapter.paragraphIndex(for: target) == index {
                                                Color.clear.frame(width: 1, height: 1)
                                                    .offset(y: chapter.style(for: index, using: geometry.typography)
                                                        .lineOffset(in: text, width: geometry.columnWidth,
                                                                    word: target - chapter.paragraphStarts[index],
                                                                    isChapterFirst: index == chapter.firstBodyParagraph))
                                                    .id("word-anchor")
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                        .id(index)
                                }
                            }
                        }
                        .frame(maxWidth: geometry.columnWidth, alignment: .leading)
                        .padding(.vertical, geometry.verticalPadding)
                        .frame(maxWidth: .infinity)
                        .background {
                            if #unavailable(iOS 18) {
                                ReaderLegacyScrollObserver(onInteraction: markReaderScrollInteraction)
                            }
                        }
                    }
                }
                .contentMargins(.bottom, geometry.audioClearance, for: .scrollContent)
                .coordinateSpace(name: "reader-scroll")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    scrollPosition.viewportHeight = height
                    scrollPosition.updateBookmarkPage(segmentID: segment.id, insets: bookmarkInsets)
                }
                .onChange(of: bookmarkInsets) { _, insets in
                    scrollPosition.updateBookmarkPage(segmentID: segment.id, insets: insets)
                }
                .onPreferenceChange(ReaderScrollTopKey.self) { top in
                    guard !paginated, currentSegment?.id == segment.id else { return }
                    scrollPosition.updateSegmentTop(top, segmentID: segment.id)
                }
                .onPreferenceChange(ReaderScrollRowsKey.self) { rows in
                    guard !paginated, currentSegment?.id == segment.id else { return }
                    // Restore, follow and a Contents jump scroll by themselves:
                    // only the reader's own scrolling counts toward the quarter.
                    if didRestoreProgress && scrollFollowTarget == nil && scrollTargetWord == nil
                        && (scrollSeek == nil || completedScrollSeek == scrollSeek) {
                        if scrollPosition.movedQuarterScreen(to: rows, segmentID: segment.id) {
                            readerDidTurnPage()
                        }
                    } else {
                        scrollPosition.chromeTravel = 0
                    }
                    scrollPosition.updateRows(rows, segmentID: segment.id)
                    scrollPosition.updateBookmarkPage(segmentID: segment.id, insets: bookmarkInsets)
                    guard let visible = rows.filter({ $0.value.maxY > 0 }).min(by: { $0.key < $1.key }) else { return }
                    scrollPosition.update(
                        segmentID: segment.id, paragraph: visible.key, offset: max(0, -visible.value.minY),
                        word: chapter.paragraphStarts[visible.key]
                    )
                    guard didRestoreProgress else { return }
                    scrollSaveTask?.cancel()
                    scrollSaveTask = Task {
                        do { try await Task.sleep(for: .milliseconds(400)) }
                        catch { return }
                        guard !paginated, selectedSegmentID == segment.id else { return }
                        saveReadingPosition()
                    }
                }
                .task(id: scrollFollowTarget) {
                    guard !followState.isRestoringBackup, let target = scrollFollowTarget, target.segmentID == segment.id,
                          scrollTargetWord == nil,
                          scrollPosition.rowFrame(paragraph: target.paragraph, segmentID: segment.id) == nil else { return }
                    // Materialize the lazy row. The marker handles positioning once mounted.
                    proxy.scrollTo(target.paragraph, anchor: .top)
                }
                .task(id: scrollSeek) { [seek = scrollSeek] in
                    guard !Task.isCancelled, let seek, seek.segmentID == segment.id else { return }
                    let target = seek.word
                    if target == 0 {
                        proxy.scrollTo("chapter-opening", anchor: .top)
                    } else if let paragraph = chapter.paragraphIndex(for: target) {
                        proxy.scrollTo(paragraph, anchor: .top)
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo("word-anchor", anchor: .top)
                    }
                    await Task.yield()
                    if !Task.isCancelled {
                        completedScrollSeek = seek
                        scrollPosition.chromeTravel = 0
                    }
                }
            }
            .id(segment.id)
            .readerScrollInteraction(markReaderScrollInteraction)
        }
    }

    private var scrollSeek: ReaderScrollSeek? {
        guard let scrollTargetWord, let segmentID = currentSegment?.id else { return nil }
        return ReaderScrollSeek(
            segmentID: segmentID, word: scrollTargetWord, paginationRevision: paginationRevision,
            restoreGeneration: scrollRestoreGeneration
        )
    }

    private func readerScrollTopMarker(padding: CGFloat = 0) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: ReaderScrollTopKey.self, value: geometry.frame(in: .named("reader-scroll")).minY - padding)
        }
    }

    func markReaderScrollInteraction() {
        cancelDuoUnfold()
        followState.suspendedUntil = Date().addingTimeInterval(4)
        if scrollTargetWord != nil { scrollTargetWord = nil }
        if scrollFollowTarget != nil { scrollFollowTarget = nil }
    }

    private func followScrollWord(_ word: Int, segment: TextSegment) {
        guard let geometry = readerGeometry, let chapter = readerChapters[segment.id],
              let index = chapter.paragraphIndex(for: word) else { return }
        let row = scrollPosition.rowFrame(paragraph: index, segmentID: segment.id)
        let readableHeight = max(1, scrollPosition.viewportHeight - geometry.audioClearance)
        if let row, row.minY >= 0, row.maxY <= readableHeight { return }

        // Most ticks land in a fully visible row. Measure only when it is
        // clipped or offscreen, and keep the current paragraph's line map.
        let key = ReaderScrollLineKey(segmentID: segment.id, paragraph: index, revision: paginationRevision)
        if followState.scrollLines?.key != key {
            let text = chapter.paragraphs[index]
            let style = chapter.style(for: index, using: geometry.typography)
            followState.scrollLines = ReaderScrollLines(
                key: key, words: style.wordLineRects(
                    in: text, width: geometry.columnWidth, isChapterFirst: index == chapter.firstBodyParagraph
                ), sentences: ReadAlongText.sentenceWordRanges(in: text)
            )
        }
        let localWord = word - chapter.paragraphStarts[index]
        guard let lines = followState.scrollLines, lines.words.indices.contains(localWord) else { return }
        var bounds = lines.words[localWord]
        if rowHighlightMode(for: segment.id) == .sentence,
           let sentence = lines.sentences.first(where: { ($0.start..<$0.end).contains(localWord) }),
           lines.words.indices.contains(sentence.start), lines.words.indices.contains(sentence.end - 1) {
            let sentenceBounds = lines.words[sentence.start].union(lines.words[sentence.end - 1])
            if sentenceBounds.height <= readableHeight { bounds = sentenceBounds }
        }
        if let row, row.minY + bounds.minY >= 0, row.minY + bounds.maxY <= readableHeight { return }

        scrollTargetWord = nil
        let target = ReaderScrollFollowTarget(segmentID: segment.id, paragraph: index, lineOffset: bounds.midY)
        if scrollFollowTarget != target { scrollFollowTarget = target }
    }

    @ViewBuilder
    /// `playerCover`: where an overlaid player begins on this leaf, if it can.
    /// What it covers is left out of VoiceOver while it shows.
    func pageSurface(
        segment: TextSegment, page: PageContent, pageIndex: Int, playerCover: ReaderPlayerCover? = nil
    ) -> some View {
        if let chapter = readerChapters[segment.id], let geometry = readerGeometry {
            Group {
                if chapter.isCover, let cover = readerCoverImage {
                    fittedReaderCover(cover)
                        .padding(.horizontal, geometry.horizontalMargin)
                        .padding(.vertical, geometry.verticalPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if pageIndex == 0 {
                            chapterOpening(chapter, geometry: geometry)
                        }
                        ReaderPageRows(geometry: geometry, chapter: chapter, page: page) { paragraph in
                            readerParagraph(
                                paragraph.text, index: paragraph.originalIndex,
                                offset: paragraph.wordOffsetWithinParagraph, segment: segment,
                                chapter: chapter, geometry: geometry
                            )
                            .modifier(ReaderCoveredRow(cover: playerCover))
                        }
                    }
                    .frame(width: geometry.columnWidth, alignment: .leading)
                    .padding(.top, pageTextTop(geometry))
                    .padding(.bottom, geometry.balancesText ? 0 : geometry.verticalPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .padding(.bottom, geometry.audioClearance)
            .coordinateSpace(.named(ReaderCoveredRow.leafSpace))
        }
    }

    private func pageTextTop(_ geometry: ReaderGeometry) -> CGFloat {
        geometry.textTop(capsuleHeight: readerCapsuleHeight)
    }

    private var readerCoverImage: Image? {
        guard book.isInLibrary else { return nil }
        return book.coverImageData.flatMap { Image(platformData: $0) }
    }

    private func fittedReaderCover(_ image: Image) -> some View {
        image.resizable()
            .scaledToFit()
            .accessibilityLabel("Cover of \(book.title)")
    }

    @ViewBuilder
    private func chapterOpening(_ chapter: ReaderChapter, geometry: ReaderGeometry) -> some View {
        if let opening = chapter.opening {
            let metrics = geometry.openingMetrics(for: opening)
            VStack(alignment: .leading, spacing: 0) {
                if let kicker = opening.kicker {
                    Text(kicker)
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(2.4)
                        .foregroundStyle(readerPalette.muted)
                        .frame(height: 16)
                        .padding(.bottom, 12)
                }
                if let title = opening.title {
                    Text(title)
                        .font(Font(geometry.typography.font(for: .title)))
                        .foregroundStyle(readerPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: metrics.titleHeight, alignment: .topLeading)
                        .accessibilityAddTraits(.isHeader)
                }
                if let byline = opening.byline {
                    Text(byline)
                        .font(Font(geometry.typography.font(for: .byline)))
                        .foregroundStyle(readerPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: metrics.bylineHeight, alignment: .topLeading)
                }
            }
            .padding(.top, metrics.top)
            .padding(.bottom, metrics.bottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func readerParagraph(
        _ text: String, index: Int, offset: Int = 0, segment: TextSegment,
        chapter: ReaderChapter, geometry: ReaderGeometry
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Lazy scroll rows and curl pages can be requested during dismissal.
            if book.isInLibrary {
                paragraphRow(
                    text: text, segmentID: segment.id, paragraphIndex: index, chunkWordOffset: offset,
                    chapter: chapter, geometry: geometry
                )
            }
            if let byline = chapter.byline(after: index, fragment: text) {
                Text(byline)
                    .font(Font(geometry.typography.font(for: .byline)))
                    .foregroundStyle(readerPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: geometry.headingHeight(byline, role: .byline), alignment: .topLeading)
                    .modifier(ReaderCoveredByline())
            }
        }
    }

    var readerSidebarRequested: Bool { iosSidebarVisible && !iosChromeHidden }

    var duoLayoutPreferences: ReaderDuoContinuity.Preferences {
        ReaderDuoContinuity.Preferences(
            configuration: readerConfigurationKey, twoPages: readerPreferences.twoPages,
            paginated: !readerPreferences.scroll, sidebarRequested: readerSidebarRequested
        )
    }

    /// The pager-routing decision shared by the reader slot, the curl
    /// surface and the keyboard shortcuts: only a genuine Duo inner
    /// division selects the adaptive pager, and it stays selected through
    /// later outer or transient ordinary measurements for this reader.
    var duoAdaptivePagerSelected: Bool { duoContinuity.usesAdaptivePager }

    private var readerConfigurationKey: String {
        [
            readerPreferences.font.rawValue, String(readerPreferences.size),
            String(readerPreferences.lineSpacing), String(Double(readerPreferences.margins.fraction)),
            String(readerPreferences.justify), String(readerPreferences.indent),
            String(readerPreferences.scroll), String(readerPreferences.dropCap), String(Double(readerPreferences.scaledSize))
        ].joined(separator: "|")
    }

    private var readerTypography: ReaderBodyStyle {
        ReaderBodyStyle(
            choice: readerPreferences.font, size: readerPreferences.scaledSize, lineSpacing: readerPreferences.lineSpacing,
            justify: readerPreferences.justify, indent: readerPreferences.indent, dropCap: readerPreferences.dropCap
        )
    }

    func readerWantsSpread(automatic: Bool, leafWidth: CGFloat, hasSpine: Bool = false) -> Bool {
        guard !readerPreferences.scroll else { return false }
        switch readerPreferences.twoPages {
        case .auto:
            return automatic && canUseReaderSpread(leafWidth: leafWidth, minimumCharacters: hasSpine ? 32 : 45)
        case .always:
            return canUseReaderSpread(leafWidth: leafWidth, minimumCharacters: 32)
        case .never: return false
        }
    }

    private func canUseReaderSpread(leafWidth: CGFloat, minimumCharacters: CGFloat) -> Bool {
        let columnWidth = ReaderTextMeasure.columnWidth(in: leafWidth, marginFraction: readerPreferences.margins.fraction)
        return columnWidth >= ReaderGeometry.averageCharacterWidth(in: readerTypography.font) * minimumCharacters
    }

    /// Keep the old pages interactive while the replacement is measured.
    /// Layout and the flat page sequence commit together with the latest word.
    func updateReaderGeometry(_ slot: ReaderSlot, force: Bool = false) {
        guard book.isInLibrary else { return }
        let scroll = readerPreferences.scroll
        let spread = !scroll && slot.leafWidth != nil
        guard let reflow = duoContinuity.observe(slot, spread: spread, didRestoreProgress: didRestoreProgress)
        else { return }
        readerSlot = slot
        paginationTask?.cancel()
        paginationTask = nil
        guard let audioClearance = slot.audioClearance else { return }
        let area = CGSize(width: spread ? (slot.leafWidth ?? slot.size.width) : slot.size.width, height: slot.size.height)
        let configuration = readerConfigurationKey
        guard force || readerPages.isEmpty || committedDisplayArea != slot.display
                || readerGeometry?.area != area || flatBoundariesUseSpread != spread
                || readerGeometry?.audioClearance != audioClearance
                || readerGeometry?.configuration != configuration
                || readerGeometry?.balancesText != slot.balancesText
                || reflow.isUnfolding else { return }
        let geometry = ReaderGeometry(
            area: area, audioClearance: audioClearance, marginFraction: readerPreferences.margins.fraction,
            typography: readerTypography, scroll: scroll, configuration: configuration,
            balancesText: slot.balancesText
        )
        let orderedIDs = (leadingCoverSegment.map { [$0.id] } ?? []) + segments.map(\.id)
        guard !orderedIDs.isEmpty else {
            readerGeometry = geometry
            return
        }
        let savedChapterID = didRestoreProgress ? nil : book.consolidatedProgress()?.currentCFI
        let chapterID = savedChapterID ?? currentSegment?.id
        let chapters = readerChapters
        let prioritize = chapterID.map { selected in [selected] + orderedIDs.filter { $0 != selected } } ?? orderedIDs
        let debounce = readerGeometry.map { $0.configuration != configuration } ?? false
        paginationRequestID &+= 1
        let requestID = paginationRequestID
        paginationTask = Task {
            defer {
                if requestID == paginationRequestID { paginationTask = nil }
            }
            if debounce {
                do { try await Task.sleep(for: .milliseconds(120)) }
                catch { return }
            }
            let pagination = Task.detached(priority: .userInitiated) { () -> [String: [PageContent]]? in
                var pages: [String: [PageContent]] = [:]
                for id in prioritize {
                    guard !Task.isCancelled else { return nil }
                    if let chapter = chapters[id] { pages[id] = geometry.pages(for: chapter) }
                }
                return pages
            }
            let result = await withTaskCancellationHandler {
                await pagination.value
            } onCancel: {
                pagination.cancel()
            }
            guard !Task.isCancelled, book.isInLibrary, duoContinuity.isCurrent(reflow), let result else { return }
            commitReaderPages(
                result, orderedIDs: orderedIDs, geometry: geometry, spread: spread, display: slot.display, reflow: reflow
            )
        }
    }

    func cancelDuoUnfold() {
        duoContinuity.cancelUnfold()
    }

    func paginatedPages(for segment: TextSegment) -> [PageContent] {
        readerPages[segment.id] ?? []
    }

    private func currentScrollWord() -> Int? {
        if let scrollTargetWord { return scrollTargetWord }
        guard let segmentID = selectedSegmentID, let chapter = readerChapters[segmentID],
              let geometry = readerGeometry else { return scrollTargetWord }
        if scrollPosition.segmentID == segmentID,
           let index = scrollPosition.paragraph, chapter.paragraphs.indices.contains(index) {
            let style = chapter.style(for: index, using: geometry.typography)
            return chapter.paragraphStarts[index] + style.firstVisibleWord(
                in: chapter.paragraphs[index], width: geometry.columnWidth,
                offset: scrollPosition.offset, isChapterFirst: index == chapter.firstBodyParagraph
            )
        }
        return stableReadingWord ?? currentPageFirstWord()
    }

    @ViewBuilder
    var readerProgressFooter: some View {
        if let segment = currentSegment, let chapter = readerChapters[segment.id], readerGeometry != nil {
            let word = stableReadingWord ?? currentPageFirstWord() ?? 0
            let narration = anchorsBySegment[segment.id] ?? []
            let end = partialFrontier == nil ? narration.map(\.endSeconds).max() : nil
            ReaderProgressFooter(
                palette: readerPalette, bookWordCount: bookWordCount, chapter: chapter,
                pageWord: word, chapterStartsOnPage: flatGlobalIndex(segmentID: segment.id, pageIdx: 0) + 1,
                pageStarts: wordLayout(for: segment).pageStarts,
                totalPages: flatTotalPages, scrollPosition: paginated ? nil : scrollPosition,
                engine: audioIsThisBook ? engine : nil,
                narrationStart: { index in
                    alignmentMap?.denseStart(segmentID: segment.id, wordIndex: index)
                        ?? narration.last(where: { $0.wordIndex <= index })?.startSeconds
                },
                narrationEnd: end
            )
        }
    }

    @ViewBuilder
    private func paragraphRow(
        text: String, segmentID: String, paragraphIndex: Int, chunkWordOffset: Int,
        chapter: ReaderChapter, geometry: ReaderGeometry
    ) -> some View {
        // Offsets must come from the segment this row RENDERS, not the
        // selected one: the page-curl prefetches the adjacent chapter's
        // page while `selectedSegmentID` still points at the old chapter,
        // and offsets summed over the wrong chapter's paragraphs broke
        // read-along highlighting and tap-to-seek on every chapter's
        // entry page.
        let paragraphWordOffset = chapter.paragraphStarts[paragraphIndex]
        // For split paragraphs the displayed text is a chunk; word indices
        // need to count from the chunk's start, not the paragraph's.
        let wordOffset = paragraphWordOffset + chunkWordOffset

        ParagraphRow(
            text: text,
            paragraphIndex: paragraphIndex,
            wordOffset: wordOffset,
            chunkWordOffset: chunkWordOffset,
            hasAudio: book.audiobookFileURL != nil,
            seekEnabled: alignmentMap != nil,
            segmentID: segmentID,
            activeWordTracker: activeWordTracker,
            highlightMode: rowHighlightMode(for: segmentID),
            annotations: annotations(forSegment: segmentID, paragraph: paragraphIndex),
            palette: readerPalette,
            typography: chapter.style(for: paragraphIndex, using: geometry.typography),
            menuWidth: geometry.paragraphMenuWidth,
            startsParagraph: chunkWordOffset == 0,
            isChapterFirst: paragraphIndex == chapter.firstBodyParagraph,
            onToggleChrome: tapReaderPage,
            onPlayFromWord: { localWordIdx in
                seekToWord(segmentID: segmentID, wordOffset: wordOffset, localIndex: localWordIdx)
            },
            onHighlight: { color in
                toggleHighlight(segmentID: segmentID, paragraphIndex: paragraphIndex, color: color)
            },
            onBookmark: {
                toggleBookmark(segmentID: segmentID, paragraphIndex: paragraphIndex)
            },
            onAddNote: {
                noteAnchor = ParagraphAnchor(segmentID: segmentID, paragraphIndex: paragraphIndex)
                noteEditingExisting = nil
                noteText = ""
            },
            onTapNote: { annotation in
                viewingNote = annotation
            },
            onDelete: { annotation in
                guard book.isInLibrary else { return }
                modelContext.delete(annotation)
                saveOrReport()
                annotationRevision &+= 1
            },
            // Word-highlight locators are PARAGRAPH-relative. The row hands
            // back chunk-local indices, so add the chunk offset before
            // storing — without it a highlight painted in chunk 2 of a split
            // paragraph persisted under the wrong word and lit up the same
            // ordinal in every chunk.
            onToggleWord: { localWordIdx in
                toggleWordHighlight(
                    segmentID: segmentID,
                    paragraphIndex: paragraphIndex,
                    wordIndex: chunkWordOffset + localWordIdx
                )
            },
            onPaintWord: { localWordIdx in
                paintWordHighlight(
                    segmentID: segmentID,
                    paragraphIndex: paragraphIndex,
                    wordIndex: chunkWordOffset + localWordIdx
                )
            },
            onPaintEnded: {
                // One canonical re-render per completed paint gesture. Doing
                // this per painted word changed the curl container's `.id`
                // mid-touch, tearing down the very text view the finger was
                // dragging in.
                annotationRevision &+= 1
            }
        )
    }

    /// Per-row read-along mode: the user's setting, degraded per chapter.
    /// Rough chapters (matched fraction under the threshold) never claim
    /// word precision — their times are mostly interpolation — but the
    /// sentence underline is coarse enough to stay honest, so word mode
    /// falls back to it there (the fallback the mismatch work deferred to
    /// sentence mode).
    func rowHighlightMode(for segmentID: String) -> HighlightMode {
        switch readAlongMode {
        case .off:      return .none
        case .sentence: return .sentence
        case .word:     return roughSegments.contains(segmentID) ? .sentence : .word
        }
    }

    func seekToWord(segmentID: String, wordOffset: Int, localIndex: Int) {
        guard let map = alignmentMap else {
            attachError = "Alignment map not loaded yet. Run Align first."
            return
        }
        let globalIdx = wordOffset + localIndex

        // Mid-alignment partial map: a word past the frontier has no dense
        // entry, and the sparse fallback would seek to the LAST aligned
        // chapter — maximally confusing. Say what's happening instead.
        if let frontier = partialFrontier,
           !partialCovers(segmentID: segmentID, wordIndex: globalIdx, map: map) {
            showSeekNotice("Not synced yet — aligned through \(frontierLabel(frontier)) so far.")
            return
        }

        // Dense per-word times (the same data the read-along highlight uses)
        // give the tapped word its own start. Falls through to the sparse
        // nearest-anchor path only for pre-dense maps.
        if let start = map.denseStart(segmentID: segmentID, wordIndex: globalIdx) {
            engine.seek(to: start)
            do {
                try engine.play()
            } catch {
                attachError = "Play failed after seek: \(error.localizedDescription)"
            }
            return
        }

        let anchor: WordAnchor
        let segWords = map.words.filter { $0.segmentId == segmentID }

        if !segWords.isEmpty {
            // Nearest anchor in the clicked chapter.
            if let preceding = segWords.filter({ $0.wordIndex <= globalIdx })
                                       .max(by: { $0.wordIndex < $1.wordIndex }) {
                anchor = preceding
            } else if let next = segWords.filter({ $0.wordIndex > globalIdx })
                                         .min(by: { $0.wordIndex < $1.wordIndex }) {
                anchor = next
            } else {
                attachError = "No usable alignment anchor near word #\(globalIdx)."
                return
            }
        } else if let fallback = nearestAnchorAcrossSegments(targetSegmentID: segmentID, map: map) {
            // Chapter has no anchors at all — fall back to the closest aligned
            // chapter. Common when greedy alignment got off-track partway through
            // a long audiobook.
            anchor = fallback
        } else {
            attachError = "No alignment anchors anywhere — try re-aligning."
            return
        }

        engine.seek(to: anchor.startSeconds)
        do {
            try engine.play()
        } catch {
            attachError = "Play failed after seek: \(error.localizedDescription)"
        }
    }

    /// Whether a partial map's dense table reaches the given word. Only
    /// meaningful while `partialFrontier` is non-nil — full maps clamp their
    /// tails, so every word is covered by construction.
    private func partialCovers(segmentID: String, wordIndex: Int, map: AlignmentMap) -> Bool {
        guard let seg = map.wordTimes.first(where: { $0.segmentId == segmentID }),
              let lastCovered = seg.wordIndices.last else { return false }
        return wordIndex <= lastCovered
    }

    /// "1h 12m" label for the partial-alignment frontier.
    func frontierLabel(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m" }
        return "\(total)s"
    }

    func showSeekNotice(_ message: String) {
        seekNotice = message
        // Several lines need longer than one.
        let seconds = 3 * UInt64(min(3, message.split(separator: "\n").count))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if seekNotice == message { seekNotice = nil }
        }
    }

    func nearestAnchorAcrossSegments(targetSegmentID: String, map: AlignmentMap) -> WordAnchor? {
        guard let targetIndex = segments.firstIndex(where: { $0.id == targetSegmentID }) else {
            return nil
        }
        let coveredSegments = Set(map.words.map { $0.segmentId })

        // Spiral outward: try preceding chapters first (more useful — gives the
        // user the LAST anchor before their click), then following chapters.
        // Single-chapter books make maxRadius 0, and `1...0` traps.
        let maxRadius = max(targetIndex, segments.count - targetIndex - 1)
        guard maxRadius >= 1 else { return nil }
        for offset in 1...maxRadius {
            for direction in [-1, 1] {
                let idx = targetIndex + direction * offset
                guard idx >= 0, idx < segments.count else { continue }
                let candidateID = segments[idx].id
                guard coveredSegments.contains(candidateID) else { continue }

                let anchors = map.words.filter { $0.segmentId == candidateID }
                                       .sorted { $0.wordIndex < $1.wordIndex }
                guard let anchor = direction == -1 ? anchors.last : anchors.first else { continue }
                return anchor
            }
        }
        return nil
    }

    // MARK: - Word seek + active-word tracking

    /// Lookup tables behind `paragraphIndex(forWordIndex:)` and
    /// `pageIndex(forWordIndex:)`, rebuilt only when the chapter or the flat
    /// pagination budget changes. Both lookups run per narrated-word change
    /// (and the DEBUG HUD's at 30 Hz) — re-tokenizing and re-paginating the
    /// whole chapter each call is exactly the main-thread stall the 10 Hz
    /// tick cap used to paper over.
    private func wordLayout(for segment: TextSegment) -> SegmentWordLayoutCache {
        let key = "\(segment.id)|\(paginationRevision)"
        if wordLayoutCache.key != key {
            let starts = readerChapters[segment.id]?.paragraphStarts ?? []
            let pageStarts = paginatedPages(for: segment).map { $0.firstWord(paragraphStarts: starts) }
            wordLayoutCache.update(key: key, paragraphStarts: starts, pageStarts: pageStarts)
        }
        return wordLayoutCache
    }

    /// Original-paragraph index (within the chapter) holding the chapter-global
    /// word `wordIndex`. Counted with `tokenizeWords` so it matches the offsets
    /// the highlight itself is keyed on.
    func paragraphIndex(forWordIndex wordIndex: Int, in segment: TextSegment) -> Int? {
        wordLayout(for: segment).paragraphIndex(forWord: wordIndex)
    }

    /// The flat-pagination page whose word range contains the chapter-global
    /// `wordIndex`, at the budget the page-curl's flat sequence paginates with.
    /// Word-exact: a long paragraph split across pages resolves to the page
    /// holding the word's own chunk, not the paragraph's first page.
    func pageIndex(forWordIndex wordIndex: Int, in segment: TextSegment) -> Int? {
        wordLayout(for: segment).pageIndex(forWord: wordIndex)
    }

    /// First chapter-global word index on the current page under the active
    /// pagination. Captured before a re-pagination so the reading position can
    /// be remapped onto the new page layout. (Internal so the iOS layout's
    /// page-size observer can reach it; `wordLayout` itself is private.)
    func currentPageFirstWord() -> Int? {
        guard let segment = currentSegment else { return nil }
        return wordLayout(for: segment).startWord(ofPage: currentPageIndex)
    }

    /// Keep the narrated word on screen while audio plays. Paginated: snap the
    /// curl to the page holding the active word. Scroll: keep its line visible.
    /// Gated so it never fights a manual turn, a drag, or a restore.
    func followNarration() {
        #if os(iOS)
        // Only follow when the engine is narrating THIS book — in background
        // mode it may be playing a different one, whose timeline says nothing
        // about this book's pages.
        guard followState.canFollowNarration(), audioIsThisBook else { return }
        guard readAlongMode != .off, engine.state == .playing else { return }
        guard !isRestoringProgress, !followState.isTurningLeaf else { return }
        guard let aw = activeWordTracker.current,
              let segment = currentSegment else { return }

        // Narration crossed into another chapter (`denseWords` is global, so
        // the active word already knows which one). Drive the chapter switch
        // the same way restore does — flag-suppressed so the chapter-change
        // handler doesn't reset the page we're about to set.
        if aw.segmentId != segment.id {
            guard let target = segments.first(where: { $0.id == aw.segmentId }) else { return }
            isRestoringProgress = true
            if paginated, flatTotalPages > 0 {
                let page = pageIndex(forWordIndex: aw.wordIndex, in: target) ?? 0
                if page == currentPageIndex { readerDidTurnPage() }
                followState.drivenPage = page
                selectedSegmentID = target.id
                currentPageIndex = page
            } else {
                selectedSegmentID = target.id
                scrollTargetWord = nil
                followScrollWord(aw.wordIndex, segment: target)
            }
            return
        }

        if paginated, flatTotalPages > 0 {
            guard let targetPage = pageIndex(forWordIndex: aw.wordIndex, in: segment) else { return }
            // Visibility is judged in the flat-global space the curl paginates
            // in — it pairs spreads as (global/2)*2, so a chapter starting on
            // an odd global page makes chapter-local pairing misjudge what's
            // actually on screen. `flatBoundariesUseSpread` is the mode the
            // flat sequence was actually built with — the curl's reality —
            // not a stale layout-path flag.
            let currentGlobal = flatGlobalIndex(segmentID: segment.id, pageIdx: currentPageIndex)
            let targetGlobal = flatGlobalIndex(segmentID: segment.id, pageIdx: targetPage)
            let visible = SyncBackupGeometry.visiblePages(
                current: currentGlobal, count: flatTotalPages,
                pairing: flatBoundariesUseSpread ? readerPagePairing : nil
            )
            guard !visible.contains(targetGlobal) else { return }
            followState.drivenPage = targetPage
            currentPageIndex = targetPage
        } else {
            followScrollWord(aw.wordIndex, segment: segment)
        }
        #endif
    }

    func refreshActiveWord() {
        // No highlight unless the engine is narrating THIS book — otherwise
        // `engine.currentTime` belongs to a different book's timeline.
        guard audioIsThisBook, let dw = activeDenseWord() else {
            if activeWordTracker.current != nil { activeWordTracker.current = nil }
            return
        }
        let changed = dw.wordIndex != activeWordTracker.current?.wordIndex
            || dw.segmentId != activeWordTracker.current?.segmentId
        guard changed else { return }
        activeWordTracker.current = WordAnchor(
            segmentId: dw.segmentId,
            wordIndex: dw.wordIndex,
            startSeconds: dw.start,
            endSeconds: dw.start + 0.25,
            audioIndex: -1,
            confidence: 1
        )
        // Before followNarration: a shadow pause drops the engine out of
        // .playing, so follow won't yank the page at the very boundary.
        updateShadowing(dw)
        followNarration()
    }

    /// Shadowing tick: watch the armed sentence and pause at its end. Word
    /// jumps that aren't the natural next-word crossing (scrubs, skips,
    /// tap-to-play) switch the mode off instead of pausing — a manual seek
    /// must never leave a surprise pause armed behind it.
    func updateShadowing(_ dw: DenseWord) {
        guard audio.shadowingEnabled, engine.state == .playing else { return }
        guard let armed = audio.shadowingArmed else {
            // Just enabled, resumed after a shadow pause, or stepped by the
            // sentence buttons: arm the sentence being narrated right now.
            if let segment = segments.first(where: { $0.id == dw.segmentId }),
               let bounds = sentenceBounds(containing: dw.wordIndex, in: segment) {
                audio.shadowingArmed = ShadowedSentence(
                    segmentID: dw.segmentId, start: bounds.start, end: bounds.end)
            }
            return
        }
        if dw.segmentId == armed.segmentID, (armed.start..<armed.end).contains(dw.wordIndex) {
            return
        }
        // Ticks arrive several times a second, so a natural crossing lands
        // within a few words past the end — or in the opening words of the
        // NEXT chapter when the sentence closed this one. Anything farther
        // is a manual seek.
        let slack = 8
        let crossedSameChapter = dw.segmentId == armed.segmentID
            && dw.wordIndex >= armed.end && dw.wordIndex < armed.end + slack
        let crossedIntoNextChapter = dw.segmentId != armed.segmentID
            && isNextSegment(dw.segmentId, after: armed.segmentID)
            && dw.wordIndex < slack
        if crossedSameChapter || crossedIntoNextChapter {
            audio.shadowingArmed = nil
            engine.pause()
        } else {
            audio.disarmShadowing()
        }
    }

    private func isNextSegment(_ id: String, after previous: String) -> Bool {
        guard let i = segments.firstIndex(where: { $0.id == previous }) else { return false }
        return segments.indices.contains(i + 1) && segments[i + 1].id == id
    }

    /// Chapter-global word range of the sentence containing `word`, via the
    /// memoized word→paragraph tables plus the shared sentence scanner.
    func sentenceBounds(containing word: Int, in segment: TextSegment) -> (start: Int, end: Int)? {
        let layout = wordLayout(for: segment)
        guard let paraIdx = layout.paragraphIndex(forWord: word),
              let paraStart = layout.firstWord(ofParagraph: paraIdx) else { return nil }
        let paras = paragraphs(of: segment.text)
        guard paraIdx < paras.count else { return nil }
        let local = word - paraStart
        guard let s = ReadAlongText.sentenceWordRanges(in: paras[paraIdx])
            .first(where: { local >= $0.start && local < $0.end }) else { return nil }
        return (paraStart + s.start, paraStart + s.end)
    }

    /// The sentence being narrated right now: chapter + chapter-global word
    /// range, from the same latency-compensated dense-word lookup the
    /// highlight uses — so replay matches what's audible, not the engine's
    /// rendered frontier. nil while unaligned, pre-roll, past a partial
    /// frontier, or when another book is loaded.
    func currentSentenceBounds() -> (segmentID: String, start: Int, end: Int)? {
        guard audioIsThisBook, let dw = activeDenseWord(),
              let segment = segments.first(where: { $0.id == dw.segmentId }),
              let bounds = sentenceBounds(containing: dw.wordIndex, in: segment) else { return nil }
        return (segment.id, bounds.start, bounds.end)
    }

    /// Replay the sentence being narrated (offset 0), or jump to the
    /// previous (-1) / next (+1) one. The seek reuses the tap-to-play path
    /// (dense per-word start, then play), so partial-map frontier handling
    /// and the sparse fallback come along for free.
    func seekToSentence(offset: Int) {
        guard let current = currentSentenceBounds(),
              let segment = segments.first(where: { $0.id == current.segmentID }) else { return }
        let target: Int?
        switch offset {
        case ..<0:
            // The sentence before this one; at the chapter top, replay the
            // first. (Crossing back into the previous chapter is a page
            // flip away — not worth the boundary bookkeeping here.)
            target = current.start > 0
                ? sentenceBounds(containing: current.start - 1, in: segment)?.start
                : current.start
        case 0:
            target = current.start
        default:
            // The word at the exclusive end IS the next sentence's first
            // word (paragraph starts are cumulative, so this holds across
            // paragraph boundaries too); nil past the chapter tail.
            target = sentenceBounds(containing: current.end, in: segment)?.start
        }
        guard let target else { return }
        // Sentence steps are shadowing-native (replay = "say it again"), so
        // they re-arm rather than disarm: clear the armed sentence and let
        // the tick arm whatever the seek lands in. Without this, "next"
        // lands exactly on the armed end and false-triggers the crossing
        // pause.
        audio.shadowingArmed = nil
        seekToWord(segmentID: segment.id, wordOffset: target, localIndex: 0)
    }

    /// Narration end of the chapter being read (audio seconds) — the sleep
    /// timer's "End of chapter" target. Computed here because the alignment
    /// map is reader state. Prefers the narrated chapter (the active word
    /// knows it) over the displayed one, and takes the max anchor end rather
    /// than trusting sort order (`anchorsBySegment` sorts by START time).
    /// nil without alignment — there's no data source for unaligned books.
    func currentChapterEndSeconds() -> TimeInterval? {
        guard audioIsThisBook else { return nil }
        guard let segID = activeWordTracker.current?.segmentId ?? currentSegment?.id,
              let anchors = anchorsBySegment[segID], !anchors.isEmpty else { return nil }
        return anchors.map(\.endSeconds).max()
    }

    private func activeDenseWord() -> DenseWord? {
        guard !denseWords.isEmpty else { return nil }
        let time = engine.audibleTime
        if let frontier = partialFrontier, time >= frontier { return nil }
        return ReadAlongTiming.word(at: time, in: denseWords)
    }

    // MARK: - Banners / bars

    var alignmentBanner: some View {
        Button {
            guard book.isInLibrary else { return }
            alignment.reopenProgress(for: book.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: alignment.isPaused ? "pause.circle" : "waveform")
                        .foregroundStyle(readerPalette.accent)
                    Text(alignment.progressDescription)
                        .foregroundStyle(readerPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let fraction = alignmentStage.progressFraction {
                        Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                            .foregroundStyle(readerPalette.muted)
                            .monospacedDigit()
                    }
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(readerPalette.accent)
                }
                if let fraction = alignmentStage.progressFraction {
                    ProgressView(value: fraction).tint(readerPalette.accent)
                }
                if let frontier = partialFrontier, frontier > 0 {
                    Text("Synced through \(frontierLabel(frontier))")
                        .font(.caption)
                        .foregroundStyle(readerPalette.muted)
                }
                if alignment.lowMatchWarning != nil {
                    Label("Very few matches. Check that the audiobook matches the book.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(readerPalette.ink)
                }
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(readerPalette.paper)
        .overlay(alignment: .top) { readerPalette.line.frame(height: 1) }
        .accessibilityLabel("Show alignment progress")
        .accessibilityValue(alignment.progressDescription)
        .accessibilityHint(alignment.lowMatchWarning == nil ? "" : "Very few matches. Open progress to check or cancel.")
        .accessibilityIdentifier("alignment.readerPill")
    }

    /// Transient "not synced yet" notice — same chrome as the completion
    /// toast, different glyph, local dismissal.
    func seekNoticeBanner(_ message: String) -> some View {
        noticeBanner(message, icon: "hourglass") {
            seekNotice = nil
        }
    }

    private func noticeBanner(_ message: String, icon: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(readerPalette.accent)
                .font(.callout)
            Text(message)
                .font(.callout)
                .foregroundStyle(readerPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(readerPalette.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(readerPalette.paper)
        .overlay(Rectangle().fill(readerPalette.line).frame(height: 1), alignment: .top)
        .transition(.opacity)
    }

    var attachAudiobookBar: some View {
        HStack(spacing: 12) {
            if let attachProgress {
                Image(systemName: "waveform")
                    .foregroundStyle(readerPalette.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Preparing audiobook…")
                        .font(.callout)
                        .foregroundStyle(readerPalette.muted)
                    ProgressView(value: attachProgress)
                        .tint(readerPalette.accent)
                }
                Button("Cancel") {
                    attachTask?.cancel()
                }
                .buttonStyle(.plain)
                .foregroundStyle(readerPalette.accent)
            } else {
                Image(systemName: "speaker.wave.2")
                    .foregroundStyle(readerPalette.muted)
                Text("No audiobook attached")
                    .font(.callout)
                    .foregroundStyle(readerPalette.muted)
                Spacer()
                Button {
                    showAudioImporter = true
                } label: {
                    Label("Attach…", systemImage: "plus")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .background(readerPalette.accent)
                .foregroundStyle(readerPalette.onAccent)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .disabled(!alignment.canBeginBookFileOperation(for: book.id))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        #if targetEnvironment(macCatalyst)
        .frame(height: 52)
        #else
        .frame(height: 64)
        #endif
        .background(readerPalette.paper)
        .overlay(Rectangle().fill(readerPalette.line).frame(height: 1), alignment: .top)
    }

    // MARK: - Computed

    var currentSegment: TextSegment? {
        guard let id = selectedSegmentID ?? segments.first?.id else { return nil }
        return readerDisplaySegment(for: id)
    }

    func readerDisplaySegment(for id: String) -> TextSegment? {
        if let cover = leadingCoverSegment, id == cover.id { return cover }
        return segments.first(where: { $0.id == id })
    }

    // MARK: - Loading

    func loadEverything() async {
        #if targetEnvironment(macCatalyst)
        finishedLoadingBookID = nil
        #endif
        await loadSegments()
        guard !Task.isCancelled, book.isInLibrary else { return }
        if let readerSlot { updateReaderGeometry(readerSlot, force: true) }
        if alignment.isRunning(for: book.id), let partial = alignment.partialMap {
            await applyAlignmentMap(partial, fileRevision: alignment.fileChangeRevision(for: book.id))
        } else {
            await loadAlignmentIfPresent()
        }
        guard !Task.isCancelled, book.isInLibrary else { return }
        audio.present(book: book, backgroundMode: backgroundAudioEnabled, map: alignmentMap)
        refreshActiveWord()
        readerDataLoaded = true
        restoreProgressIfReady()
        #if targetEnvironment(macCatalyst)
        finishedLoadingBookID = book.id
        #endif
    }

    private func restoreProgressIfReady() {
        guard readerDataLoaded, !flatPageBoundaries.isEmpty, !didRestoreProgress else { return }
        let previousPage = currentPageIndex
        restoreProgress()
        if previousPage != currentPageIndex { openingPageIndex = currentPageIndex }
        didRestoreProgress = true
        savedTextPosition = persistedTextPosition
        saveReadingPosition(opening: true)
    }

    private var stableReadingWord: Int? {
        guard let anchor = readingAnchor, anchor.segmentID == currentSegment?.id,
              anchor.pageIndex == currentPageIndex else { return nil }
        return anchor.word
    }

    private func commitReaderPages(
        _ pages: [String: [PageContent]], orderedIDs: [String], geometry: ReaderGeometry, spread: Bool,
        display: ReaderDisplayArea, reflow: ReaderDuoContinuity.Reflow
    ) {
        let wasScroll = readerGeometry?.scroll == true
        let readingWord = wasScroll ? currentScrollWord() : (stableReadingWord ?? currentPageFirstWord())
        let reading = currentSegment.flatMap { segment in
            readingWord.map { ReaderDuoContinuity.Anchor(segmentID: segment.id, word: $0) }
        }
        if !wasScroll && geometry.scroll { scrollPosition.reset() }
        readerGeometry = geometry
        readerPages = pages
        flatBoundariesUseSpread = spread
        if !spread { readerPagePairing = ReaderPagePairing() }
        flatPageBoundaries = orderedIDs.map { ($0, pages[$0]?.count ?? 0) }
        committedDisplayArea = display
        paginationRevision &+= 1
        if let position = duoContinuity.resolvePosition(
            for: reflow, didRestoreProgress: didRestoreProgress, reading: reading,
            narration: {
                guard !followState.isRestoringBackup, audioIsThisBook, engine.state == .playing,
                      let word = activeDenseWord() else { return nil }
                return ReaderDuoContinuity.Anchor(segmentID: word.segmentId, word: word.wordIndex)
            },
            pageIndex: { anchor in
                guard let segment = readerDisplaySegment(for: anchor.segmentID) else { return nil }
                return pageIndex(forWordIndex: anchor.word, in: segment)
            }
        ) {
            let (segmentID, page, word) = (position.anchor.segmentID, position.page, position.anchor.word)
            if selectedSegmentID != segmentID {
                isRestoringProgress = true
                selectedSegmentID = segmentID
            }
            readingAnchor = (segmentID, page, word)
            currentPageIndex = page
            if position.placesPageOnRight {
                readerPagePairing = ReaderPagePairing(rightPage: flatGlobalIndex(segmentID: segmentID, pageIdx: page))
            }
            if geometry.scroll {
                scrollFollowTarget = nil
                scrollTargetWord = word
                followState.suspendedUntil = Date().addingTimeInterval(4)
            }
            saveReadingPosition(wordOverride: word)
        }
        restoreProgressIfReady()
    }

    /// Total flat page count across every chapter at the current budget.
    var flatTotalPages: Int {
        flatPageBoundaries.reduce(0) { $0 + $1.count }
    }

    /// Convert (chapter, pageInChapter) into the flat global page index.
    func flatGlobalIndex(segmentID: String, pageIdx: Int) -> Int {
        var sum = 0
        for (id, count) in flatPageBoundaries {
            if id == segmentID {
                return sum + max(0, min(pageIdx, count - 1))
            }
            sum += count
        }
        return 0
    }

    /// Inverse: flat global index → (chapter, pageInChapter). Returns nil
    /// if the boundaries haven't been computed yet (segments still loading).
    func flatSegmentAndPage(forGlobalIndex global: Int) -> (segmentID: String, pageIdx: Int)? {
        guard !flatPageBoundaries.isEmpty else { return nil }
        var remaining = global
        for (id, count) in flatPageBoundaries {
            if remaining < count {
                return (id, remaining)
            }
            remaining -= count
        }
        // Past the end — clamp to the last page of the last chapter.
        if let last = flatPageBoundaries.last {
            return (last.segmentID, last.count - 1)
        }
        return nil
    }

    func loadSegments() async {
        guard book.isInLibrary else { return }
        loadingSegments = true
        defer { loadingSegments = false }
        guard let url = book.resolvedEbookURL else {
            loadError = "Book file is missing. Re-import this title from the library."
            return
        }
        do {
            guard let importer = EBookImporterRegistry.importer(for: url) else {
                loadError = "Unsupported book format."
                return
            }
            let imported = try await importer.importBook(from: url)
            // The reader can be dismissed and the book removed while parsing.
            guard !Task.isCancelled, book.isInLibrary else { return }
            var chapters: [String: ReaderChapter] = [:]
            var wordCount = 0
            var chapterNumber = 1
            let hasCover = (book.coverImageData ?? imported.coverImageData) != nil
            for segment in imported.segments {
                let chapter = ReaderChapter(
                    segment: segment, number: chapterNumber, author: book.author, bookStartWord: wordCount,
                    hasCover: hasCover, presentation: imported.readerPresentation[segment.id]
                )
                chapters[segment.id] = chapter
                wordCount += chapter.wordCount
                if chapter.opening != nil { chapterNumber += 1 }
            }
            let coverID = "$echoleaf.cover"
            if hasCover, imported.readerCoverHref != nil, chapters[coverID] == nil,
               !chapters.values.contains(where: \.isCover) {
                let cover = TextSegment(id: coverID, title: "Cover", text: "")
                leadingCoverSegment = cover
                chapters[coverID] = ReaderChapter(
                    segment: cover, number: 0, author: "", bookStartWord: 0, hasCover: true
                )
            } else {
                leadingCoverSegment = nil
            }
            readerChapters = chapters
            bookWordCount = wordCount
            segments = imported.segments
            // Backfill cover for books imported before the filename
            // heuristic in OPFDelegate.result() landed — those `Book`
            // rows have `coverImageData == nil` even though the EPUB on
            // disk contains a usable cover image. Re-parsing on every
            // load is wasteful, so only write when the slot is empty
            // AND the freshly-parsed EPUB produced cover bytes.
            if book.coverImageData == nil, let cover = imported.coverImageData {
                book.coverImageData = downsampledCoverData(cover)
                saveOrReport()
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: - Reading progress

    private struct SavedTextPosition: Equatable {
        let segmentID: String
        let word: Int
        let page: Int
    }

    private var persistedTextPosition: SavedTextPosition? {
        book.progress.map {
            SavedTextPosition(segmentID: $0.currentCFI, word: $0.firstWordIndex, page: $0.currentPageIndex)
        }
    }

    private func restoreChangedTextPosition(force: Bool = false) {
        guard readerIsVisible, didRestoreProgress, book.isInLibrary, let persistedTextPosition,
              force || persistedTextPosition != savedTextPosition else { return }
        cancelDuoUnfold()
        scrollSaveTask?.cancel()
        if !force { scrollPosition.reset() }
        scrollRestoreGeneration &+= 1
        scrollTargetWord = nil
        scrollFollowTarget = nil
        followState.suspendedUntil = Date().addingTimeInterval(4)
        savedTextPosition = persistedTextPosition
        restoreProgress(preferCarPlay: false)
        saveReadingPosition()
    }

    func restoreProgress(preferCarPlay: Bool = true) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if preferCarPlay, audioIsThisBook, audio.isCarPlayPlayback, readAlongMode != .off,
           let word = activeWordTracker.current,
           let segment = segments.first(where: { $0.id == word.segmentId }) {
            let page = pageIndex(forWordIndex: word.wordIndex, in: segment) ?? 0
            isRestoringProgress = selectedSegmentID != segment.id
            followState.drivenPage = page
            selectedSegmentID = segment.id
            currentPageIndex = page
            readingAnchor = (segment.id, page, word.wordIndex)
            if !paginated { scrollTargetWord = word.wordIndex }
            return
        }
        #endif
        if let progress = book.consolidatedProgress(),
           !progress.currentCFI.isEmpty,
           let segment = readerDisplaySegment(for: progress.currentCFI) {
            // Suppress the chapter-change page reset for this one assignment
            // so the saved page index survives. The flag clears on the next
            // selectedSegmentID change handler.
            isRestoringProgress = selectedSegmentID != progress.currentCFI
            selectedSegmentID = progress.currentCFI
            // Older stores only have a page index. Later versions use the
            // same saved word for both paged and continuous reading.
            if progress.firstWordIndex >= 0,
               let page = pageIndex(forWordIndex: progress.firstWordIndex, in: segment) {
                currentPageIndex = page
                readingAnchor = (segment.id, page, progress.firstWordIndex)
                if !paginated { scrollTargetWord = progress.firstWordIndex }
            } else {
                currentPageIndex = min(max(0, progress.currentPageIndex), max(0, paginatedPages(for: segment).count - 1))
                if !paginated { scrollTargetWord = currentPageFirstWord() }
            }
        } else if selectedSegmentID == nil {
            selectedSegmentID = leadingCoverSegment?.id ?? segments.first?.id
        }
    }

    private func saveReadingPosition(wordOverride: Int? = nil, opening: Bool = false) {
        guard readerIsVisible, didRestoreProgress, !followState.isNavigatingBackup, let segmentID = selectedSegmentID,
              let chapter = readerChapters[segmentID], book.isInLibrary,
              persistedTextPosition == savedTextPosition else { return }

        let progress: ReadingProgress
        if let existing = book.progress {
            progress = existing
        } else {
            let new = ReadingProgress(book: book)
            modelContext.insert(new)
            // Force the inverse — SwiftData doesn't reliably populate
            // `book.progress` from `progress.book = book` until the next
            // change-tracking cycle. Without this the next save call sees
            // `book.progress` still nil and inserts ANOTHER row, and so on.
            book.progress = new
            progress = new
        }

        let firstWord = wordOverride ?? (paginated ? (stableReadingWord ?? currentPageFirstWord()) : currentScrollWord())
        let scrollPage = firstWord.flatMap { word in currentSegment.flatMap { pageIndex(forWordIndex: word, in: $0) } }
        let savedPage = paginated ? currentPageIndex : (scrollPage ?? currentPageIndex)
        // The resume anchor may be inside a reflowed page. The library's
        // percentage comes from the visible page start at the current budget.
        let pageWord = paginated ? currentPageFirstWord() : firstWord
        // The text reader has no physical page location for scanned PDFs.
        progress.recordReadingPosition(
            segmentID: segmentID, page: savedPage, word: firstWord,
            visibleBookWord: bookWordCount > 0 ? chapter.bookStartWord + (pageWord ?? 0) : nil,
            wordCount: bookWordCount > 0 ? bookWordCount : nil, opening: opening
        )
        savedTextPosition = persistedTextPosition
        if modelContext.hasChanges { saveOrReport() }
    }

    /// Background mode, another book playing, user wants THIS book now: switch
    /// the shared engine to it, resume at its saved position, and play.
    func activateThisBookAudio() {
        guard book.isInLibrary, audio.switchTo(book: book, map: alignmentMap) else { return }
        try? engine.play()
    }

    /// Whether to offer "play this audiobook" instead of live transport: only
    /// in background mode, when this book has audio but the shared engine is
    /// currently loaded with a different book.
    var showSwitchToAudioBar: Bool {
        book.audiobookFileURL != nil && !audioIsThisBook && audio.hasAudio
            && audio.preservesCurrentBook(backgroundMode: backgroundAudioEnabled)
    }

    /// Message for the audio bar when THIS book's audio is unplayable: the
    /// coordinator recorded a load failure for it, or (legacy path) the
    /// engine itself sits in `.error` while loaded with it. nil = healthy.
    var audioLoadErrorMessage: String? {
        if let message = audio.loadError(for: book) { return message }
        if audioIsThisBook, case .error(let message) = engine.state { return message }
        return nil
    }

    /// Retry from the audio bar's error row. `switchTo` re-runs the failed
    /// load (the failed book never became `loadedBookID`, so it won't no-op)
    /// and clears the recorded failure on success.
    func retryAudioLoad() {
        guard book.isInLibrary else { return }
        audio.switchTo(book: book, map: alignmentMap)
    }

    func loadAlignmentIfPresent(clearIfMissing: Bool = true) async {
        guard book.isInLibrary else { return }
        let generation = alignmentApplyGeneration
        let fileRevision = alignment.fileChangeRevision(for: book.id)
        let service = AlignmentService(modelContext: modelContext)
        let map = await service.loadAlignmentMap(for: book)
        guard !Task.isCancelled, book.isInLibrary, generation == alignmentApplyGeneration,
              fileRevision == alignment.fileChangeRevision(for: book.id),
              map != nil || clearIfMissing else { return }
        await applyAlignmentMap(map, fileRevision: fileRevision)
    }

    /// Swap the reader's alignment map and rebuild the derived indexes off
    /// the main actor — flattening + sorting hundreds of thousands of dense
    /// entries used to run on @MainActor at every book open and repeatedly
    /// per align cycle. The generation guard drops a build that a newer
    /// apply (partial swap, attach reset) superseded while it ran.
    func applyAlignmentMap(_ map: AlignmentMap?, fileRevision: Int? = nil) async {
        alignmentApplyGeneration += 1
        let generation = alignmentApplyGeneration
        let indexes = await AlignmentIndexes.build(from: map)
        guard book.isInLibrary, generation == alignmentApplyGeneration else { return }
        if let fileRevision, fileRevision != alignment.fileChangeRevision(for: book.id) { return }
        alignmentMap = map
        anchorsBySegment = indexes.anchorsBySegment
        denseWords = indexes.denseWords
        roughSegments = indexes.roughSegments
        if let fileRevision { displayedAlignmentFileRevision = fileRevision }
        if readerDataLoaded, let map, partialFrontier == nil, !followState.isRestoringBackup {
            audio.restoreWordPositionIfNeeded(for: book, map: map)
        }
        activeWordTracker.current = nil
        refreshActiveWord()
    }

    // MARK: - Alignment

    func runAlignment() {
        requestAlignment(using: alignmentChoice)
    }

    private func requestAlignment(using choice: AlignmentChoice) {
        guard book.isInLibrary else { return }
        if let busy = alignment.startBlockedReason(for: book.id) {
            showSeekNotice(busy)
            return
        }
        // One question at a time.
        guard !checkingAlignmentModel, alignmentPrompt == nil else { return }
        let realign = alignmentMap != nil
        let audioURL = book.resolvedAudiobookURL
        checkingAlignmentModel = true
        Task { @MainActor in
            // A cached transcript of this audio skips the model entirely.
            let needsDownload = await WhisperAligner.needsModelDownload(
                for: choice, audioURL: audioURL, allowOtherTranscriptModels: !realign
            )
            checkingAlignmentModel = false
            guard readerIsVisible, book.isInLibrary else { return }
            if let busy = alignment.startBlockedReason(for: book.id) {
                showSeekNotice(busy)
            } else if let consent = AlignmentConsent.align(
                choice: choice, needsDownload: needsDownload, realign: alignmentMap != nil
            ) {
                alignmentPrompt = consent
            } else {
                startAlignment(using: choice)
            }
        }
    }

    private func startAlignment(using choice: AlignmentChoice, allowOtherTranscriptModels: Bool = true) {
        guard book.isInLibrary else { return }
        if let message = alignment.start(
            book: book, modelContext: modelContext, choice: choice,
            allowOtherTranscriptModels: allowOtherTranscriptModels
        ) {
            showSeekNotice(message)
        }
    }

    // MARK: - Helpers

    func chapterTitle(_ segment: TextSegment, index: Int) -> String {
        ReadAlongText.chapterTitle(for: segment, index: index)
    }

    func displayChapterLabel(for segment: TextSegment) -> String {
        if readerChapters[segment.id]?.isCover == true { return "Cover" }
        guard let index = segments.firstIndex(where: { $0.id == segment.id }) else { return "" }
        return ReadAlongText.chapterLabel(for: segment, index: index)
    }

    func paragraphs(of text: String) -> [String] {
        ReadAlongText.paragraphs(in: text)
    }

    var audioContentTypes: [UTType] {
        // Some providers use a legacy M4B identifier. Include the audio
        // umbrella so selecting other audio yields an explicit format error.
        [.audio] + [UTType("com.apple.iTunes.audiobook")].compactMap { $0 }
            + AudiobookFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    #if targetEnvironment(macCatalyst)
    private var readyIncomingAudiobook: IncomingAudiobook? {
        guard book.isInLibrary, let audiobookHandoff, audiobookHandoff.targetID == book.id,
              let request = audiobookHandoff.request, finishedLoadingBookID == book.id,
              !readerPresentationActive, alignment.canBeginBookFileOperation(for: book.id) else { return nil }
        return request
    }

    private func receiveIncomingAudiobook(id: IncomingAudiobook.ID) {
        guard let audiobookHandoff, let incomingAudiobook = readyIncomingAudiobook,
              incomingAudiobook.id == id else { return }
        if loadError != nil || segments.isEmpty {
            attachError = "Open a readable book before attaching an audiobook."
        } else if incomingAudiobook.urls.isEmpty {
            attachError = "No audiobook files were received."
        } else {
            attachAudio(incomingAudiobook.urls, retaining: incomingAudiobook)
        }
        audiobookHandoff.consume(id: id)
    }
    #endif

    func handleAudioPicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls) where urls.count > 1:
            do {
                try urls.forEach(AudiobookFormat.validateExtension)
            } catch {
                attachError = error.localizedDescription
                return
            }
            // Resolve the stitch order up front (track tags, natural-sort
            // fallback) so the confirm alert shows exactly what will play.
            Task { @MainActor in
                pendingAudioParts = await ImportService.resolvedPartOrder(urls)
            }
        case .success(let urls):
            attachAudio(urls)
        case .failure(let error):
            attachError = error.localizedDescription
        }
    }

    func attachAudio(_ urls: [URL], retaining incomingAudiobook: IncomingAudiobook? = nil) {
        guard !urls.isEmpty, book.isInLibrary else { return }
        let bookID = book.id
        guard alignment.beginBookFileOperation(for: bookID) else {
            attachError = "Wait for this book’s current audio or sync operation to finish."
            return
        }
        let revision = UUID()
        attachRevision = revision
        attachTask = Task { @MainActor in
            defer {
                // Clearing the routed request relinquishes the library's
                // reference. Keep its Finder grants alive through import.
                withExtendedLifetime(incomingAudiobook) {}
                alignment.endBookFileOperation(for: bookID)
                attachRevision = UUID()
                attachProgress = nil
                attachTask = nil
            }
            do {
                if urls.count > 1 || urls.contains(where: AudiobookFormat.requiresConversion) { attachProgress = 0 }
                let service = ImportService(modelContext: modelContext)
                try await service.attachAudiobook(urls, to: book, onCommit: {
                    audio.unload(ifBookID: bookID)
                    #if os(iOS) && !targetEnvironment(macCatalyst)
                    watchTransfers?.attachmentChanged(for: bookID)
                    #endif
                }) { fraction in
                    Task { @MainActor in
                        if attachRevision == revision { attachProgress = max(attachProgress ?? 0, fraction) }
                    }
                }
                // Drop the in-memory alignment too — `attachAudiobook`
                // already deleted the on-disk JSON and nulled the
                // book.alignmentMapURL, but the reader holds a
                // separate cached copy that the page-curl reads for
                // play-from-here. Without this the UI keeps "Re-align"
                // available against stale anchors until the next book
                // open.
                alignment.alignmentFileChanged(for: bookID)
                await applyAlignmentMap(nil)
                // A library backup's sync may have been waiting for this audio.
                let restored = await LibraryBackupPending.afterAudioAttach(
                    to: book, context: modelContext, alignment: alignment
                )
                if let restored { await applyAlignmentMap(restored, fileRevision: alignment.fileChangeRevision(for: bookID)) }
                // The commit stopped the old audio before dropping the in-memory map.
                audio.switchTo(book: book, map: restored)
                if restored == nil { promptAlignAfterAttach() }
            } catch is CancellationError {
                // Preparation stopped before the new attachment was installed.
            } catch {
                attachError = error.localizedDescription
            }
        }
    }

    /// Offer alignment the moment audio attaches — read-along is the
    /// flagship, and the old flow ended in silence until the user found
    /// the Align pill on their own. First attach and Replace audiobook
    /// both land here (everything routes through `attachAudio`). Skipped
    /// while a job runs: starting another would only hit the busy toast.
    private func promptAlignAfterAttach() {
        guard !alignment.isRunning else { return }
        let minutes = max(1, Int((book.totalDurationSeconds / WhisperAligner.realtimeFactor / 60).rounded()))
        let choice = alignmentChoice
        let audioURL = book.resolvedAudiobookURL
        guard !checkingAlignmentModel else { return }
        checkingAlignmentModel = true
        Task { @MainActor in
            let needsDownload = await WhisperAligner.needsModelDownload(
                for: choice, audioURL: audioURL, allowOtherTranscriptModels: true
            )
            checkingAlignmentModel = false
            guard readerIsVisible, !alignment.isRunning, alignmentPrompt == nil else { return }
            alignmentPrompt = AlignmentConsent.afterAttach(
                choice: choice, needsDownload: needsDownload, estimateMinutes: choice == .normal ? minutes : nil,
                background: AlignmentBackgroundRun.behavior
            )
        }
    }
}

struct ReaderAudioRequest: Equatable {
    enum Action { case offer, chooseFile }
    let bookID: UUID
    let action: Action

    /// Set once the reader has offered to add the audiobook after import.
    /// Removed with the book.
    static func offeredKey(for bookID: UUID) -> String {
        "inkandecho.offeredAudiobookAfterImport.\(bookID.uuidString)"
    }
}

// MARK: - Sync backup

extension ReaderView {
    func closeReaderOptions(_ action: @escaping @MainActor () -> Void) {
        readerOptionAction = action
        showReaderOptions = false
    }

    @ViewBuilder
    var audioSyncActions: some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let watchTransfers {
            Button("Send to Watch", systemImage: "applewatch") {
                closeReaderOptions { watchTransfers.sendFromPhone(book) }
            }
        }
        #endif
        let fileActionsDisabled = !alignment.canBeginBookFileOperation(for: book.id)
        let alignDisabled = fileActionsDisabled || checkingAlignmentModel || alignmentPrompt != nil
        let backupDisabled = fileActionsDisabled || loadingSegments || loadError != nil
        let offersNormal = alignmentMap.map {
            AlignmentChoice.isFastModel(alignmentChoice.modelIdentifier) || AlignmentChoice.isFastModel($0.modelIdentifier)
        } ?? false
        Button {
            closeReaderOptions { runAlignment() }
        } label: {
            let title = if offersNormal && alignmentChoice == .normal {
                "Re-align with Normal"
            } else {
                alignmentMap != nil ? "Re-align audio" : "Align audio"
            }
            Label(title, systemImage: "waveform.path")
        }
        .disabled(alignDisabled)
        if offersNormal && alignmentChoice != .normal {
            Button("Re-align with Normal", systemImage: "waveform.path") {
                closeReaderOptions { requestAlignment(using: .normal) }
            }
            .disabled(alignDisabled)
        }
        Button {
            closeReaderOptions { showAudioImporter = true }
        } label: {
            Label("Replace audiobook…", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(fileActionsDisabled)
        readerPalette.line.frame(height: 1)
        if book.alignmentMapURL != nil {
            Button {
                closeReaderOptions { exportSyncBackup() }
            } label: {
                Label("Export sync backup", systemImage: "square.and.arrow.up")
            }
            .disabled(backupDisabled)
        }
        Button {
            closeReaderOptions { showSyncBackupImporter = true }
        } label: {
            Label("Import sync backup", systemImage: "square.and.arrow.down")
        }
        .disabled(backupDisabled)
    }

    @ViewBuilder
    private func applySyncBackupPanels(to content: some View) -> some View {
        #if targetEnvironment(macCatalyst)
        let reader = content.background {
            Color.clear.fileImporter(isPresented: $showSyncBackupImporter, allowedContentTypes: [.json]) { @Sendable result in
                Task { @MainActor in handleSyncBackupPicked(result) }
            }
        }
        #else
        let reader = content.background {
            ReaderFileImporter(isPresented: $showSyncBackupImporter, contentTypes: [.json], palette: readerPalette) { urls in
                if let url = urls.first { handleSyncBackupPicked(.success(url)) }
            }
        }
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst)
        reader.sheet(item: $syncBackupShare) { item in
            SyncBackupShareSheet(url: item.url, palette: readerPalette) { error in
                syncBackupShare = nil
                syncBackupError = error
            }
        }
        #else
        reader.fileExporter(
            isPresented: $showSyncBackupExporter,
            document: syncBackupDocument,
            contentTypes: [.json],
            defaultFilename: syncBackupDocument?.fileName
        ) { @Sendable result in
            Task { @MainActor in
                syncBackupDocument = nil
                if case .failure(let error) = result { syncBackupError = error.localizedDescription }
            }
        } onCancellation: { @Sendable in
            Task { @MainActor in syncBackupDocument = nil }
        }
        #endif
    }

    private func exportSyncBackup() {
        guard book.isInLibrary else { return }
        let bookID = book.id
        guard alignment.beginBookFileOperation(for: bookID) else {
            syncBackupError = "Wait for this book’s current audio or sync operation to finish."
            return
        }
        saveReadingPosition()
        if audioIsThisBook { audio.checkpointPlayingProgress() }
        let input = AlignmentInput(segments: segments)
        syncBackupWorkingMessage = "Preparing sync backup…"
        Task { @MainActor in
            defer {
                alignment.endBookFileOperation(for: bookID)
                syncBackupWorkingMessage = nil
            }
            do {
                let data = try await SyncBackupExporter.data(for: book, input: input)
                let fileName = SyncBackup.fileName(for: book.title)
                #if os(iOS) && !targetEnvironment(macCatalyst)
                syncBackupShare = try await SyncBackupShare.prepare(data, fileName: fileName)
                #else
                syncBackupDocument = LibraryBackupDocument(data: data, fileName: fileName)
                showSyncBackupExporter = true
                #endif
            } catch {
                syncBackupError = error.localizedDescription
            }
        }
    }

    private func handleSyncBackupPicked(_ result: Result<URL, Error>) {
        guard book.isInLibrary else { return }
        let source: URL
        switch result {
        case .success(let url):
            source = url
        case .failure(let error):
            syncBackupError = error.localizedDescription
            return
        }
        let host = backupRestoreHost
        guard backupRestore.begin(host) else {
            syncBackupError = "Wait for this book’s current audio or sync operation to finish."
            return
        }
        let title = book.title
        syncBackupWorkingMessage = "Restoring sync backup…"
        Task { @MainActor in
            defer { syncBackupWorkingMessage = nil }
            do {
                let restored = try await backupRestore.restore(from: source, host: host)
                guard readerIsVisible else {
                    if restored.hasDetails {
                        alignment.showBackupNotice(bookTitle: title, message: restored.notice, failed: restored.failed)
                    }
                    return
                }
                if restored.annotations != nil { annotationRevision &+= 1 }
                if restored.failed && backupRestore.question == nil {
                    syncBackupError = restored.notice
                } else {
                    showSeekNotice(restored.notice)
                }
            } catch {
                if readerIsVisible {
                    syncBackupError = error.localizedDescription
                } else {
                    alignment.showBackupNotice(bookTitle: title, message: error.localizedDescription, failed: true)
                }
            }
        }
    }

    private var backupRestoreHost: BackupRestoreHost {
        BackupRestoreHost(
            book: book, input: AlignmentInput(segments: segments), service: AlignmentService(modelContext: modelContext),
            alignment: alignment, follow: followState,
            isVisible: { readerIsVisible && book.isInLibrary },
            settleGeometry: { await waitForBackupGeometry() },
            savePlace: {
                saveReadingPosition()
                if audioIsThisBook { audio.checkpointPlayingProgress() }
            },
            playerTime: { audioIsThisBook ? engine.currentTime : nil },
            geometry: { backupRestoreGeometry(for: $0) },
            anchorWord: { backupRestoreAnchor },
            applyMap: { await applyAlignmentMap($0, fileRevision: $1) },
            navigate: { beginNavigationToCommittedBackupPlace($0) },
            reloadUntilCurrent: { await reloadAlignmentUntilCurrent() },
            // A follow target set before the hold may be stale by now.
            didRelease: { scrollFollowTarget = nil }
        )
    }

    /// Polls until the reader can be measured: pagination done, no turn in
    /// flight, and a scroll view placed. Bounded, so a layout that never
    /// settles falls back to section 4.3 instead of holding the import.
    private func waitForBackupGeometry() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        // Let the view deliver any geometry change already queued before
        // reading the flat sequence or the continuous viewport.
        await Task.yield()
        while readerIsVisible && loadError == nil && !Task.isCancelled && ContinuousClock.now < deadline {
            if paginationTask == nil, didRestoreProgress, !followState.isTurningLeaf, let segmentID = currentSegment?.id,
               paginated || (scrollPosition.hasGeometry(for: segmentID)
                   && (scrollSeek == nil || completedScrollSeek == scrollSeek)) { return true }
            try? await Task.sleep(for: .milliseconds(16))
        }
        return false
    }

    private var backupRestoreAnchor: Int {
        let segmentID = currentSegment?.id
        let chapter = segmentID.flatMap { readerChapters[$0] }
        let word = paginated ? (stableReadingWord ?? currentPageFirstWord()) : currentScrollWord()
        return SyncBackupGeometry.anchorWord(
            chapterStart: chapter?.bookStartWord, isCover: chapter?.isCover == true, pageWord: word
        )
    }

    private func backupRestoreGeometry(for place: SyncBackupPlace? = nil) -> SyncBackupGeometry? {
        guard let segmentID = currentSegment?.id else { return nil }
        if paginated {
            let target = place.flatMap { place in
                readerDisplaySegment(for: place.segmentID).flatMap { segment in
                    pageIndex(forWordIndex: place.segmentWord, in: segment).map {
                        flatGlobalIndex(segmentID: place.segmentID, pageIdx: $0)
                    }
                }
            }
            // No adaptiveSinglePage here, unlike bookmarkPage: it only applies
            // to the Duo's adaptive pager showing one page while the spread
            // pagination is still committed. That slot already started a
            // single-page pagination (updateReaderGeometry runs synchronously
            // for Duo slots and repaginates whenever spread changes), and
            // this is read only after waitForBackupGeometry sees
            // paginationTask == nil, when flatBoundariesUseSpread is false.
            return .pages(
                current: flatGlobalIndex(segmentID: segmentID, pageIdx: currentPageIndex), count: flatTotalPages,
                pairing: flatBoundariesUseSpread ? readerPagePairing : nil, target: target
            )
        }
        return .scroll(
            segmentID: segmentID,
            isFirstSegment: segmentID == SyncBackupGeometry.firstDisplayedSegmentID(
                cover: leadingCoverSegment, segments: segments
            ),
            segmentTop: scrollPosition.segmentTop(for: segmentID).map(Double.init),
            height: Double(scrollPosition.viewportHeight),
            words: place?.segmentID == segmentID ? visibleScrollWords(segmentID: segmentID) : nil
        )
    }

    private func visibleScrollWords(segmentID: String) -> ClosedRange<Int>? {
        guard let chapter = readerChapters[segmentID], let geometry = readerGeometry else { return nil }
        let height = scrollPosition.viewportHeight
        var first: Int?
        var last: Int?
        for (index, frame) in scrollPosition.visibleRows(for: segmentID) where chapter.paragraphs.indices.contains(index) {
            let style = chapter.style(for: index, using: geometry.typography)
            let lines = style.wordLineRects(
                in: chapter.paragraphs[index], width: geometry.columnWidth, isChapterFirst: index == chapter.firstBodyParagraph
            )
            for (word, line) in lines.enumerated() where frame.minY + line.maxY > 0 && frame.minY + line.minY < height {
                let offset = chapter.paragraphStarts[index] + word
                if first == nil { first = offset }
                last = offset
            }
        }
        guard let first, let last else { return nil }
        return first...last
    }

    private func goToBackupPlace(_ question: BackupPlaceQuestion) {
        let host = backupRestoreHost
        Task { @MainActor in
            guard let result = await backupRestore.goThere(question, host: host) else { return }
            if result.failed || result == .busy, let notice = result.notice { showSeekNotice(notice) }
        }
    }

    private func beginNavigationToCommittedBackupPlace(_ result: AlignmentService.ProgressRestoreResult) -> Bool {
        guard case .applied = result else { return false }
        audio.applyCommittedBackupAudio(result, for: book)
        guard readerIsVisible else { return false }
        followState.isNavigatingBackup = true
        restoreChangedTextPosition(force: true)
        return true
    }

    private func dismissBackupQuestion() {
        backupRestore.dismiss(host: backupRestoreHost)
    }

    private func backupFileRevisionChanged(_ revision: Int) {
        if backupRestore.dismissIfStale(revision: revision, host: backupRestoreHost) == nil,
           !followState.isRestoringBackup, revision != displayedAlignmentFileRevision {
            Task { await loadAlignmentIfPresent() }
        }
    }

    private func reloadAlignmentUntilCurrent() async {
        // A different file operation can finish while the question is open
        // or after Go There releases its guard.
        while readerIsVisible && book.isInLibrary {
            let revision = alignment.fileChangeRevision(for: book.id)
            if revision == displayedAlignmentFileRevision { break }
            await loadAlignmentIfPresent()
            if !book.isInLibrary || revision == alignment.fileChangeRevision(for: book.id) { break }
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
private struct SyncBackupShare: Identifiable, Sendable {
    let url: URL
    var id: URL { url }

    nonisolated static func prepare(_ data: Data, fileName: String) async throws -> Self {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return Self(url: url)
    }
}

private struct SyncBackupShareSheet: UIViewControllerRepresentable {
    let url: URL
    let palette: ReaderPalette
    let onCompletion: @MainActor @Sendable (String?) -> Void

    func makeCoordinator() -> URL { url }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { @Sendable _, _, _, error in
            let message = error?.localizedDescription
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            Task { @MainActor in onCompletion(message) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
        controller.overrideUserInterfaceStyle = palette.interfaceStyle
        controller.view.tintColor = UIColor(palette.accent)
    }

    static func dismantleUIViewController(_ controller: UIActivityViewController, coordinator: URL) {
        try? FileManager.default.removeItem(at: coordinator.deletingLastPathComponent())
    }
}
#endif

// MARK: - Reader data types

enum SidebarTab: String, CaseIterable {
    case chapters
    case bookmarks
    case highlights
    case notes
}

enum ReaderBedsidePresentation {
    case manual
    case tent
}

struct AudioTimeWatcher: View {
    let engine: AudioEngine
    var samplesAudibleSeconds = false
    let onTick: () -> Void

    var body: some View {
        let time = samplesAudibleSeconds ? engine.audibleTime.rounded(.down) : engine.currentTime
        Color.clear.onChange(of: time, initial: samplesAudibleSeconds) { _, _ in onTick() }
    }
}

private struct ReaderFollowingSidebar<Target: Hashable, Rows: View>: View {
    let bookID: UUID
    let tracker: ActiveWordTracker
    let selection: Target?
    let narratedTarget: (WordAnchor) -> Target?
    @ViewBuilder let rows: (Target?) -> Rows
    @Environment(AudioCoordinator.self) private var audio

    var body: some View {
        let narrated = audio.loadedBookID == bookID && audio.engine.state == .playing
            ? tracker.current.flatMap(narratedTarget) : nil
        ScrollViewReader { proxy in
            ScrollView {
                rows(narrated)
            }
            .onChange(of: narrated ?? selection, initial: true) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
        }
    }
}

/// Holds the currently-narrated word for aligned audio. Class so
/// `@Observable` invalidates only views that read `current` (visible
/// `ParagraphRow`s) — `ReaderView.body` doesn't touch it, so the rest of
/// the reader stays stable across word-level updates during playback.
@Observable
final class ActiveWordTracker {
    var current: WordAnchor?
}

/// Derived lookup structures for one alignment map, built off the main
/// actor by `ReaderView.applyAlignmentMap` — the flatten + sort touches
/// every dense entry (hundreds of thousands on a long audiobook).
struct AlignmentIndexes: Sendable {
    /// Anchors grouped by segment, start-time sorted. The audio tick hits
    /// this lookup ~10×/sec; pre-sorting avoids re-sorting per tick.
    var anchorsBySegment: [String: [WordAnchor]] = [:]
    /// Every book word with its narration start time, flattened across all
    /// chapters and time-sorted for the read-along binary search.
    var denseWords: [DenseWord] = []
    /// Chapters under the rough-match threshold.
    var roughSegments: Set<String> = []

    /// Runs on the cooperative pool (nonisolated async), never the
    /// caller's actor.
    nonisolated static func build(from map: AlignmentMap?) async -> AlignmentIndexes {
        guard let map else { return AlignmentIndexes() }
        var indexes = AlignmentIndexes()
        indexes.roughSegments = map.roughSegmentIDs()

        var byStart: [String: [WordAnchor]] = [:]
        for anchor in map.words {
            byStart[anchor.segmentId, default: []].append(anchor)
        }
        for k in byStart.keys {
            byStart[k]?.sort { $0.startSeconds < $1.startSeconds }
        }
        indexes.anchorsBySegment = byStart

        indexes.denseWords = ReadAlongTiming.denseWords(in: map)
        return indexes
    }
}

/// Narration-follow bookkeeping. Plain class (never invalidates SwiftUI):
/// `suspendedUntil` is written from the scroll view's drag observer at
/// touch-move rate, and nothing in `body` reads either field — they only
/// gate `followNarration()`, which runs from audio-tick handlers.
final class FollowState {
    /// Follow won't drive the page/scroll position before this instant.
    var suspendedUntil: Date?
    /// The page the last follow-driven turn targeted; consumed by the
    /// `currentPageIndex` onChange so manual turns stay distinguishable.
    var drivenPage: Int?
    enum CurlSurface { case legacy, adaptiveSingle, adaptiveSpread }
    private var activeCurls: Set<CurlSurface> = []
    var isTurningLeaf: Bool { !activeCurls.isEmpty }
    var scrollLines: ReaderScrollLines?
    private(set) var isRestoringBackup = false
    var isNavigatingBackup = false

    func canFollowNarration(at date: Date = .now) -> Bool {
        !isRestoringBackup && (suspendedUntil.map { date >= $0 } ?? true)
    }

    func beginBackupRestore() {
        isRestoringBackup = true
    }

    func finishBackupRestore(at date: Date = .now) {
        suspendedUntil = date.addingTimeInterval(4)
        isRestoringBackup = false
    }

    func setCurl(_ surface: CurlSurface, turning: Bool) {
        if turning { activeCurls.insert(surface) }
        else { activeCurls.remove(surface) }
    }
}

struct ReaderScrollFollowTarget: Hashable {
    let segmentID: String
    let paragraph: Int
    let lineOffset: CGFloat
}

private struct ReaderScrollSeek: Hashable {
    let segmentID: String
    let word: Int
    let paginationRevision: Int
    let restoreGeneration: Int
}

struct ReaderScrollLineKey: Equatable {
    let segmentID: String
    let paragraph: Int
    let revision: Int
}

struct ReaderScrollLines {
    let key: ReaderScrollLineKey
    let words: [CGRect]
    let sentences: [(start: Int, end: Int)]
}

/// Word→paragraph and word→page lookup tables for one (chapter, budget),
/// memoized by `ReaderView.wordLayout(for:)`. Deliberately a plain class —
/// not `@Observable`, never invalidates SwiftUI — because it's a derived
/// cache: it must be refreshable mid-body (the DEBUG HUD reads it during
/// view evaluation, where `@State` writes are illegal) and consultable per
/// narrated-word change without re-rendering the reader.
final class SegmentWordLayoutCache {
    private(set) var key: String = ""
    /// `paragraphStarts[p]` = chapter-global index of paragraph `p`'s first word.
    private var paragraphStarts: [Int] = []
    /// `pageStarts[g]` = chapter-global index of page `g`'s first word, at the
    /// budget the flat page-curl sequence paginates with.
    private(set) var pageStarts: [Int] = []

    func update(key: String, paragraphStarts: [Int], pageStarts: [Int]) {
        self.key = key
        self.paragraphStarts = paragraphStarts
        self.pageStarts = pageStarts
    }

    func paragraphIndex(forWord word: Int) -> Int? {
        readerContainerIndex(for: word, starts: paragraphStarts)
    }

    func pageIndex(forWord word: Int) -> Int? {
        readerContainerIndex(for: word, starts: pageStarts)
    }

    /// Chapter-global index of the paragraph's first word, for jumping to a
    /// paragraph by way of the word→page table.
    func firstWord(ofParagraph p: Int) -> Int? {
        paragraphStarts.indices.contains(p) ? paragraphStarts[p] : nil
    }

    /// Chapter-global index of the page's first word — the budget-independent
    /// anchor persisted with reading progress.
    func startWord(ofPage p: Int) -> Int? {
        pageStarts.indices.contains(p) ? pageStarts[p] : nil
    }


}

struct ParagraphAnchor: Identifiable, Equatable {
    let segmentID: String
    let paragraphIndex: Int
    var id: String { "\(segmentID)#p\(paragraphIndex)" }
}

/// Where the expanded player begins on the Duo spread's right leaf, in leaf
/// points, while it shows there. Observed by that leaf's rows.
@MainActor @Observable
final class ReaderPlayerCover {
    var coveredFrom: CGFloat?
}

/// Leaves what an overlaid player covers out of VoiceOver: a row that starts
/// under it is hidden, and a row that runs under it is read only down to it.
struct ReaderCoveredRow: ViewModifier {
    nonisolated static let leafSpace = "reader-leaf"
    let cover: ReaderPlayerCover?
    @State private var frame: CGRect?

    func body(content: Content) -> some View {
        let coverage = Self.coverage(of: frame, coveredFrom: cover?.coveredFrom)
        content
            .environment(\.readerAccessibleHeight, coverage.partialHeight)
            .onGeometryChange(for: CGRect?.self) { proxy in
                cover == nil ? nil : proxy.frame(in: .named(Self.leafSpace))
            } action: { frame = $0 }
            .accessibilityHidden(coverage == .hidden)
    }

    enum Coverage: Equatable {
        case open
        /// The row's height above the player.
        case partial(CGFloat)
        /// The row starts under the player.
        case hidden

        var partialHeight: CGFloat? {
            if case .partial(let height) = self { return height }
            return nil
        }
    }

    /// A row wholly under the player is hidden by SwiftUI; passing the text
    /// view a height of zero or less would make it an accessibility
    /// container of its own and bring the row back.
    static func coverage(of frame: CGRect?, coveredFrom top: CGFloat?) -> Coverage {
        guard let top, let frame, frame.maxY > top else { return .open }
        let visible = (top - frame.minY).rounded()
        return visible > 0 ? .partial(visible) : .hidden
    }
}

/// A byline closes its paragraph, so when the player covers part of the
/// paragraph it covers the byline too.
struct ReaderCoveredByline: ViewModifier {
    @Environment(\.readerAccessibleHeight) private var accessibleHeight

    func body(content: Content) -> some View {
        content.accessibilityHidden(accessibleHeight != nil)
    }
}

extension EnvironmentValues {
    @Entry var readerAccessibleHeight: CGFloat? = nil
}

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import InkAndEchoCore

extension Book {
    /// A saved deletion detaches the model and resets isDeleted. SwiftUI
    /// can still evaluate outgoing cards after the query drops the row.
    @MainActor var isInLibrary: Bool { modelContext != nil && !isDeleted }
}

/// The grid can request identity, menus and badges later, after removal.
/// Leave the external cover on the model until a visible card needs it.
private struct LibraryItem: Identifiable {
    let id: UUID
    let hasAudio: Bool
    let book: Book

    @MainActor init(_ book: Book) {
        id = book.id
        hasAudio = book.audiobookFileURL != nil
        self.book = book
    }
}

/// Library sort orders. In-memory over an unsorted `@Query`:
/// `SortDescriptor` can't traverse the optional `progress` relationship,
/// and "recently read" lives on `progress.lastReadAt`.
enum LibrarySort: String, CaseIterable, Identifiable {
    case lastRead
    case added
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lastRead: return "Recently read"
        case .added:    return "Recently added"
        case .title:    return "Title"
        }
    }
}

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    let alignment: AlignmentCoordinator
    let audio: AudioCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var appScheme
    @Environment(\.deviceColorScheme) private var deviceScheme
    @Environment(\.appTheme) private var theme
    @State private var announcedAlignmentNotice: UUID?
    @State private var alignmentBannerInsets = EdgeInsets()
    private var readerPreferences = ReaderPreferences()

    private var alignmentPalette: ReaderPalette {
        readerPreferences.palette(scheme: deviceScheme ?? appScheme)
    }
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @Environment(PhoneWatchTransfers.self) private var watchTransfers: PhoneWatchTransfers?
    @State private var didEnterBackground = false
    #endif
    @State private var didRestoreInitialBook = false
    @Query private var queriedBooks: [Book]
    private var books: [Book] { queriedBooks.filter { $0.isInLibrary } }
    @AppStorage("inkandecho.librarySort") private var librarySortRaw: String = LibrarySort.lastRead.rawValue
    @State private var selectedBook: Book?
    @State private var windowID = UUID()
    @State private var readerAudioRequest: ReaderAudioRequest?
    @State private var showingImporter = false
    @State private var importing = false
    @State private var importError: String?
    @State private var removalConfirmation: LibraryBookRemoval?
    @State private var removalExportBookID: UUID?
    @State private var removalDocument: LibraryBackupDocument?
    @State private var showRemovalExporter = false
    /// From asking for the exporter until finishRemovalExport, which runs a
    /// turn after the exporter's binding turns false.
    @State private var removalExporterOpened = false
    @State private var removalExportError: String?
    #if DEBUG && targetEnvironment(simulator)
    @State private var removalTestAlerts = 0
    #endif
    @State private var showSettings = false
    @State private var showSourceGuide = false
    @AppStorage("inkandecho.lastOpenedBookID") private var lastOpenedBookID: String = ""
    private let resumeBookRouter = ResumeCurrentBookRouter.shared
    @State private var hasBeenActive = false
    @AppStorage(AppSettings.hasCompletedOnboardingKey) private var hasCompletedOnboarding: Bool = false
    /// UUID of the installed demo book — "Try it" opens the existing copy
    /// instead of installing a second one. Cleared implicitly by deletion:
    /// a stale ID just means the next "Try it" reinstalls.
    @AppStorage("inkandecho.demoBookID") private var demoBookID: String = ""
    #if targetEnvironment(macCatalyst)
    @Environment(MacFileOpenRouter.self) private var fileOpenRouter: MacFileOpenRouter?
    @State private var showHelp = false
    @State private var dropIsTargeted = false
    @State private var processingFileOpen = false
    @State private var audiobookHandoff = MacAudiobookHandoff()
    @State private var showingAudiobookConfirmation = false
    @State private var backupModel = LibraryBackupModel()
    #endif

    var body: some View {
        libraryPresentations
            .onAppear {
                ICloudSync.shared.connect(context: modelContext, alignment: alignment, audio: audio)
                ICloudSync.shared.reading(selectedBook?.id, window: windowID)
                #if os(iOS) && !targetEnvironment(macCatalyst)
                ICloudSync.shared.audioChanged = { [transfers = watchTransfers] id in transfers?.attachmentChanged(for: id) }
                #endif
                LibraryBackupPending.notify = { [alignment] title in
                    alignment.showBackupNotice(bookTitle: title, message: LibraryBackupPending.notice(for: title))
                }
            }
            .onDisappear { ICloudSync.shared.reading(nil, window: windowID) }
            .onGeometryChange(for: EdgeInsets.self) { geometry in
                guard let division = SurfaceDivisionLayout(geometry: geometry),
                      division.first.maxX < division.second.minX else { return EdgeInsets() }
                let pane = division.first.width >= division.second.width ? division.first : division.second
                return EdgeInsets(top: 0, leading: pane.minX, bottom: 0, trailing: geometry.size.width - pane.maxX)
            } action: { insets in
                alignmentBannerInsets = insets
            }
            .allowsHitTesting(!alignment.showsProgress)
            .accessibilityHidden(alignment.showsProgress)
            .overlay {
                if alignment.showsProgress {
                    AlignmentProgressView(alignment: alignment, palette: alignmentPalette)
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase != .active { audio.checkpointPlayingProgress() }
                alignment.setSceneActive(phase == .active, modelContext: modelContext)
                if phase != .inactive { ICloudSync.shared.syncNow() }
            }
    }

    private var libraryPresentations: some View {
        let restoreTrigger = bookRestoreTrigger
        return withRemovalPresentation(libraryContent)
            .background(theme.canvas.ignoresSafeArea())
            .focusedSceneValue(\.libraryCommands, libraryCommands)
            .task(id: restoreTrigger) {
                guard restoreTrigger != .inactive else { return }
                // UIKit can ask for navigation and status-bar preferences
                // while attaching or rotating the foreground scene.
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
                // Leave time for App Intents to deliver a cold request before
                // the initial book opens. A request restarts this task and
                // skips the delay. A live scene never gets this grace period.
                if restoreTrigger == .activation, !didRestoreInitialBook, selectedBook == nil,
                   audio.hasLaunchPlaybackCandidate {
                    do { try await Task.sleep(for: .milliseconds(500)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                if !didRestoreInitialBook && selectedBook != nil { audio.discardLaunchPlayback() }
                restoreBookForActiveScene()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    audio.expirePausedSleepTimer()
                    hasBeenActive = true
                } else if phase == .background, hasBeenActive {
                    // The initial restore task can be cancelled by a fast
                    // departure before it gets its turn on the main queue.
                    audio.discardLaunchPlayback()
                    #if os(iOS) && !targetEnvironment(macCatalyst)
                    didEnterBackground = true
                    #endif
                }
            }
            .onChange(of: selectedBook) { _, newValue in
                ICloudSync.shared.reading(newValue?.id, window: windowID)
                if readerAudioRequest?.bookID != newValue?.id { readerAudioRequest = nil }
                if let id = newValue?.id.uuidString, id != lastOpenedBookID {
                    lastOpenedBookID = id
                }
                #if targetEnvironment(macCatalyst)
                audiobookHandoff.setTarget(newValue?.id)
                #endif
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: ebookContentTypes
            ) { result in
                handleImportPicker(result)
            }
            .alert("Import failed", isPresented: Binding(
                // Waits behind the removal export: SwiftUI drops an alert
                // asked for over it (an audiobook opened from Files).
                get: { importError != nil && !showsRemovalPresentation },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) { importError = nil }
                // The DRM churn moment: a failed import is where users
                // discover their store purchase isn't a file. Point at
                // sources that are.
                Button("Where to find books") {
                    importError = nil
                    showSourceGuide = true
                }
            } message: {
                Text(importError ?? "")
            }
            .sheet(isPresented: $showSourceGuide) {
                SourceGuideView()
            }
            .fullScreenCover(isPresented: Binding(
                get: { !hasCompletedOnboarding },
                set: { _ in }
            )) {
                OnboardingView(
                    mode: .firstRun(onImport: {
                        hasCompletedOnboarding = true
                        #if targetEnvironment(macCatalyst)
                        showingImporter = fileOpenRouter?.hasPendingRequests != true
                        #else
                        showingImporter = true
                        #endif
                    },
                    onTryDemo: {
                        hasCompletedOnboarding = true
                        openDemoBook()
                    })
                )
            }
            .modifier(SettingsPresentation(isPresented: $showSettings))
            #if targetEnvironment(macCatalyst)
            .libraryBackupFlow(backupModel, service: LibraryBackupService(modelContext: modelContext, alignment: alignment, audio: audio))
            .sheet(isPresented: $showHelp) {
                EcholeafHelpView()
            }
            .alert(
                "Attach Audiobook?",
                isPresented: $showingAudiobookConfirmation,
                presenting: audiobookHandoff.pending
            ) { request in
                Button(request.urls.count > 1 ? "Stitch and Attach" : "Attach") {
                    audiobookHandoff.confirm(id: request.id)
                }
                Button("Cancel", role: .cancel) { audiobookHandoff.consume(id: request.id) }
            } message: { request in
                Text(audiobookConfirmationMessage(request))
            }
            #endif
    }

    @ViewBuilder
    private var libraryContent: some View {
        #if targetEnvironment(macCatalyst)
        rootLayout
            .environment(audiobookHandoff)
            .background(MacWindowChrome(
                title: selectedBook?.title ?? "Echoleaf",
                hidesTitle: selectedBook != nil
            ))
            .safeAreaInset(edge: .top, spacing: 0) {
                if let pending = audiobookHandoff.pending, audiobookHandoff.request == nil {
                    audiobookDestinationBar(for: pending)
                }
            }
            .overlay {
                if dropIsTargeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(theme.accent, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropIsTargeted) { providers in
                fileOpenRouter?.acceptDrop(providers) ?? false
            }
            .onChange(of: fileOpenRouter?.nextID, initial: true) { _, _ in
                processMacFileOpenQueue()
            }
            .onChange(of: canProcessMacFileOpen) { _, _ in
                processMacFileOpenQueue()
            }
            .onChange(of: confirmableAudiobookID) { _, id in
                if id != nil { showingAudiobookConfirmation = true }
            }
        #else
        rootLayout
            .onOpenURL { url in
                handleOpenURL(url)
            }
        #endif
    }

    /// The library's own presentations outside the removal chain. The
    /// app-level sheets (store recovery, the watch's) are left out: they are
    /// modal and come only at launch or by the user's own action.
    private var showsOtherLibraryPresentation: Bool {
        #if targetEnvironment(macCatalyst)
        if showingAudiobookConfirmation || showHelp || backupModel.sheet != nil || backupModel.isBusy
            || backupModel.failure != nil { return true }
        #endif
        return !hasCompletedOnboarding || showingImporter || showSettings || showSourceGuide || importError != nil
    }

    private var canUseLibraryCommands: Bool {
        !alignment.showsProgress && !showsOtherLibraryPresentation
            && removalConfirmation == nil && removalExportBookID == nil && removalExportError == nil
    }

    private var libraryCommands: LibraryCommands {
        let canPresent: Bool
        #if targetEnvironment(macCatalyst)
        canPresent = canUseLibraryCommands && !importing && !processingFileOpen
        #else
        canPresent = canUseLibraryCommands && !importing
        #endif
        let canPlay = canUseLibraryCommands && selectedBook == nil && audio.hasAudio
        var commands = LibraryCommands(isPlaying: canPlay && audio.engine.state == .playing)
        if canPresent {
            commands.importBook = presentBookImporter
            commands.showSettings = presentSettings
            #if targetEnvironment(macCatalyst)
            commands.showHelp = { showHelp = true }
            let backup = LibraryBackupService(modelContext: modelContext, alignment: alignment, audio: audio)
            if !backupModel.isBusy {
                commands.backUpLibrary = { backupModel.startBackup(backup) }
                commands.restoreLibrary = { backupModel.startRestore() }
            }
            #endif
        }
        if canPlay {
            switch audio.engine.state {
            case .ready, .playing, .paused: commands.togglePlayback = toggleLibraryPlayback
            case .idle, .loading, .error: break
            }
        }
        return commands
    }

    private func presentBookImporter() { showingImporter = true }

    private func presentSettings() { showSettings = true }

    private func toggleLibraryPlayback() {
        if audio.engine.state == .playing {
            audio.engine.pause()
        } else {
            try? audio.engine.play()
        }
    }

    /// The full-screen alignment progress and the export's preparation
    /// cover the library and the reader: keep them from assistive tech too.
    /// The grid hides; a pushed reader stays listed (SwiftUI did not apply a
    /// later accessibilityHidden there) but its controls are disabled.
    private var coversLibrary: Bool { preparesRemovalExport || alignment.showsProgress }

    private var rootLayout: some View {
        NavigationStack {
            libraryGrid
                // Set inside the stack: hidden from outside, the stack's
                // hosted content stayed in the accessibility tree.
                .accessibilityHidden(coversLibrary)
                .safeAreaInset(edge: .top, spacing: 0) { alignmentBanner }
                .navigationTitle("Library")
                .appNavigationBar(theme, backgroundVisibility: libraryNavigationBarBackgroundVisibility)
                .navigationBarTitleDisplayMode(libraryTitleDisplayMode)
                .navigationDestination(item: $selectedBook) { book in
                    if book.isInLibrary {
                        ReaderView(book: book, audio: audio, libraryAudioRequest: $readerAudioRequest, alignment: alignment)
                            .environment(audio)
                            .environment(\.modelContext, modelContext)
                            .id(book.id)
                    }
                }
                .toolbar {
                    libraryToolbar
                }
        }
        // Keeps the toolbar from VoiceOver and Full Keyboard Access too.
        .disabled(coversLibrary)
        .tint(theme.accent)
        .environment(audio)
        .environment(\.libraryPresentationActive, !canUseLibraryCommands)
    }

    @ViewBuilder
    private var alignmentBanner: some View {
        if selectedBook == nil, !alignment.showsProgress, scenePhase == .active,
           let notice = alignment.backupNotice ?? alignment.notice {
            AlignmentResultBanner(notice: notice, palette: alignmentPalette, isBackup: alignment.backupNotice?.id == notice.id) {
                alignment.dismissNotice(notice.id)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .padding(alignmentBannerInsets)
            .onAppear {
                guard announcedAlignmentNotice != notice.id else { return }
                announcedAlignmentNotice = notice.id
                AccessibilityNotification.Announcement(
                    "\(notice.bookTitle). \(notice.message)"
                ).post()
            }
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        #if targetEnvironment(macCatalyst)
        importToolbarItem
        sortToolbarItem
        settingsToolbarItem
        #else
        if #available(iOS 27.1, *) {
            importToolbarItem.visibilityPriority(.high)
            sortToolbarItem.visibilityPriority(.high)
            settingsToolbarItem.visibilityPriority(.high)
        } else {
            importToolbarItem
            sortToolbarItem
            settingsToolbarItem
        }
        #endif
    }

    private var importToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: presentBookImporter) {
                if importing {
                    #if targetEnvironment(macCatalyst)
                    ProgressView().controlSize(.small)
                    #else
                    if #available(iOS 27.1, *) {
                        Label("Importing Book…", systemImage: "hourglass")
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    #endif
                } else {
                    toolbarLabel("Import Book…", symbol: "plus", font: .system(size: 16, weight: .semibold))
                }
            }
            .disabled(importing)
            .tint(theme.accent)
        }
    }

    private var sortToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort by", selection: librarySort) {
                    ForEach(LibrarySort.allCases) { sort in
                        Text(sort.label).tag(sort)
                    }
                }
            } label: {
                toolbarLabel("Sort Library", symbol: "arrow.up.arrow.down", font: .system(size: 14, weight: .medium))
            }
            .tint(theme.inkSoft)
        }
    }

    private var settingsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: presentSettings) {
                toolbarLabel("Settings", symbol: "gearshape", font: .system(size: 16))
            }
            .tint(theme.inkSoft)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("library.settings")
        }
    }

    @ViewBuilder
    private func toolbarLabel(_ title: LocalizedStringKey, symbol: String, font: Font) -> some View {
        #if targetEnvironment(macCatalyst)
        Label(title, systemImage: symbol)
        #else
        if #available(iOS 27.1, *) {
            Label(title, systemImage: symbol)
        } else {
            Image(systemName: symbol).font(font)
        }
        #endif
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var libraryNavigationBarBackgroundVisibility: Visibility {
        #if !targetEnvironment(macCatalyst)
        // A forced opaque background covers the large title on a cold launch.
        // The Library canvas supplies the edge color when the bar is transparent.
        if #available(iOS 26, *) { return .automatic }
        #endif
        return .visible
    }

    private var libraryTitleDisplayMode: NavigationBarItem.TitleDisplayMode {
        #if targetEnvironment(macCatalyst)
        .inline
        #else
        .large
        #endif
    }

    @ViewBuilder
    private var libraryGrid: some View {
        #if targetEnvironment(macCatalyst)
        libraryShelf(isDivided: false)
        #else
        if #available(iOS 27.1, *) {
            adaptiveLibraryGrid
        } else {
            libraryShelf(isDivided: false)
        }
        #endif
    }

    private var adaptiveLibraryGrid: some View {
        GeometryReader { geometry in
            let division = SurfaceDivisionLayout(geometry: geometry)
            let layout = division.map { AnyLayout($0) } ?? AnyLayout(VStackLayout(spacing: 0))
            layout {
                libraryShelf(isDivided: division != nil)
                if division != nil {
                    ScrollView {
                        VStack(spacing: 24) {
                            if let hero = continueBook { continueCard(for: hero) }
                            if audio.hasAudio { libraryMiniPlayer }
                            if continueBook == nil {
                                LibraryImportButton(onImport: presentBookImporter)
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.center)
                    .scrollContentBackground(.hidden)
                    .background(theme.canvas)
                }
            }
            .background(theme.canvas.ignoresSafeArea())
        }
    }

    private func libraryShelf(isDivided: Bool) -> some View {
        grid(showsContinue: !isDivided)
            .background(theme.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // A pushed reader covers the library's now-playing bar.
                if !isDivided, audio.hasAudio { libraryMiniPlayer }
            }
    }

    private var libraryMiniPlayer: some View {
        LibraryMiniPlayer(
            title: audio.loadedTitle,
            author: audio.loadedAuthor,
            coverData: audio.loadedCoverData,
            engine: audio.engine,
            onOpen: {
                if let id = audio.loadedBookID {
                    selectedBook = modelContext.book(withID: id)
                }
            }
        )
        .frame(maxWidth: libraryActionWidth)
        .frame(maxWidth: .infinity)
    }

    private var librarySort: Binding<LibrarySort> {
        Binding(
            get: { LibrarySort(rawValue: librarySortRaw) ?? .lastRead },
            set: { librarySortRaw = $0.rawValue }
        )
    }

    /// Resume-first: never-opened books fall back to `addedAt`, so a fresh
    /// import still surfaces at the top of "Recently read".
    private var sortedBooks: [Book] {
        switch librarySort.wrappedValue {
        case .lastRead:
            return books.sorted {
                ($0.progress?.lastReadAt ?? $0.addedAt) > ($1.progress?.lastReadAt ?? $1.addedAt)
            }
        case .added:
            return books.sorted { $0.addedAt > $1.addedAt }
        case .title:
            return books.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    /// Most recently read book — the Continue hero card's subject.
    private var continueBook: Book? {
        books.compactMap { book in book.progress.map { (book, $0.lastReadAt) } }
            .max(by: { $0.1 < $1.1 })?.0
    }

    private func continueCard(for book: Book) -> some View {
        let item = LibraryItem(book)
        return ContinueCard(book: book) {
            selectedBook = modelContext.book(withID: item.id)
        }
        #if targetEnvironment(macCatalyst)
        .modifier(MacLibraryHover(cornerRadius: 10))
        .contextMenu { bookActions(for: item) }
        #endif
        .frame(maxWidth: libraryActionWidth)
    }

    @ViewBuilder
    private func grid(showsContinue: Bool) -> some View {
        if books.isEmpty {
            LibraryEmptyState(showsImport: showsContinue, onImport: presentBookImporter)
        } else {
            ScrollView {
                VStack(spacing: 24) {
                    if showsContinue, let hero = continueBook { continueCard(for: hero) }
                    LazyVGrid(columns: gridColumns, spacing: 28) {
                        ForEach(sortedBooks.map(LibraryItem.init)) { item in libraryTile(for: item) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: libraryContentWidth)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func libraryTile(for item: LibraryItem) -> some View {
        Button {
            selectedBook = modelContext.book(withID: item.id)
        } label: {
            BookCard(book: item.book)
        }
        .buttonStyle(.plain)
        #if targetEnvironment(macCatalyst)
        .modifier(MacLibraryHover(cornerRadius: 6))
        #endif
        .contextMenu { bookActions(for: item) }
        .overlay(alignment: .topLeading) {
            if alignment.isRunning(for: item.id) {
                alignmentBadge(for: item.id).padding(6)
            }
        }
    }

    private func alignmentBadge(for bookID: UUID) -> some View {
        Button {
            alignment.reopenProgress(for: bookID)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: alignment.isPaused ? "pause.circle" : "waveform")
                if alignment.isPaused {
                    Text("Paused")
                } else if let fraction = alignment.stage?.progressFraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                } else {
                    Text("Aligning…")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(alignmentPalette.onAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(alignmentPalette.accent, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show alignment progress")
        .accessibilityValue(alignment.progressDescription)
        .accessibilityIdentifier("alignment.libraryBadge")
    }

    private var ebookContentTypes: [UTType] {
        let extensions = EBookImporterRegistry.supportedExtensions + EBookImporterRegistry.scrivenerExtensions
        let fileTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        // Extension lookup defaults to public.data and can miss a Scrivener package.
        let projectType = UTType("com.literatureandlatte.scrivener3.scriv")
        // Let the importer explain unknown regular files.
        return [.data] + fileTypes + [projectType].compactMap { $0 }
    }

    private var gridColumns: [GridItem] {
        let adaptive = [GridItem(.adaptive(minimum: 132, maximum: 176), spacing: 24, alignment: .top)]
        #if targetEnvironment(macCatalyst)
        return adaptive
        #else
        if #available(iOS 27.1, *) { return adaptive }
        let count = horizontalSizeClass == .regular ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: count)
        #endif
    }

    private var libraryContentWidth: CGFloat {
        #if targetEnvironment(macCatalyst)
        1040
        #else
        if #available(iOS 27.1, *) { 1040 } else { .infinity }
        #endif
    }

    private var libraryActionWidth: CGFloat {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *) { return 560 }
        #endif
        return .infinity
    }

    @ViewBuilder
    private func bookActions(for item: LibraryItem) -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if item.hasAudio { PhoneWatchBookAction(bookID: item.id) }
        #endif
        #if targetEnvironment(macCatalyst)
        Button {
            selectedBook = modelContext.book(withID: item.id)
        } label: {
            Label("Open Book", systemImage: "book")
        }
        #endif
        // Hidden while the book's files are busy, like the reader's Attach.
        if !item.hasAudio && alignment.canBeginBookFileOperation(for: item.id) {
            Button {
                guard let book = modelContext.book(withID: item.id), book.audiobookFileURL == nil else { return }
                readerAudioRequest = ReaderAudioRequest(bookID: item.id, action: .chooseFile)
                selectedBook = book
            } label: {
                Label("Add Audiobook…", systemImage: "headphones")
            }
        }
        Button(role: .destructive) {
            guard removalExportBookID == nil, let book = modelContext.book(withID: item.id) else { return }
            removalConfirmation = LibraryBookRemoval(book: book)
        } label: {
            Label("Remove from Library", systemImage: "trash")
        }
        .disabled(removalExportBookID != nil)
    }

    private func handleImportPicker(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            importBook(at: url)
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    /// Shared by the file picker and mobile "Open in…" URLs.
    private func importBook(at url: URL) {
        importing = true
        Task { @MainActor in
            defer { importing = false }
            do {
                openAfterEbookImport(try await importEbook(from: url))
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func importEbook(from url: URL) async throws -> Book {
        try await ImportService(modelContext: modelContext).importBook(from: url)
    }

    private func openAfterEbookImport(_ book: Book) {
        if book.audiobookFileURL == nil, book.id.uuidString != demoBookID {
            readerAudioRequest = ReaderAudioRequest(bookID: book.id, action: .offer)
        }
        selectedBook = book
    }

    #if targetEnvironment(macCatalyst)
    private var canProcessMacFileOpen: Bool {
        canUseLibraryCommands && !audiobookHandoff.readerHasModal(for: selectedBook?.id)
            && !importing && !processingFileOpen && audiobookHandoff.pending == nil
    }

    private func processMacFileOpenQueue() {
        guard canProcessMacFileOpen, let items = fileOpenRouter?.takeNext() else { return }
        processingFileOpen = true
        Task { @MainActor in
            defer { processingFileOpen = false }
            var audioFiles: [ScopedIncomingFile] = []
            var ebookFiles: [ScopedIncomingFile] = []
            var failures: [String] = []
            for item in items {
                switch item {
                case .success(let file) where AudiobookFormat.isAudioFile(file.url):
                    audioFiles.append(file)
                case .success(let file):
                    ebookFiles.append(file)
                case .failure(let error):
                    failures.append(error.localizedDescription)
                }
            }

            var importedBook: Book?
            importing = !ebookFiles.isEmpty
            for file in ebookFiles {
                do {
                    importedBook = try await importEbook(from: file.url)
                } catch {
                    failures.append("\(file.url.lastPathComponent)\n\(error.localizedDescription)")
                }
            }
            importing = false

            if audioFiles.isEmpty {
                if let importedBook { openAfterEbookImport(importedBook) }
            } else {
                let urls = await ImportService.resolvedPartOrder(audioFiles.map(\.url))
                // A dropped ebook and its audio can go straight into the
                // reader. With multiple ebooks, let the user choose the match.
                let target: Book?
                switch ebookFiles.count {
                case 0: target = selectedBook
                case 1: target = importedBook
                default: target = nil
                }
                selectedBook = target
                audiobookHandoff.stage(IncomingAudiobook(urls: urls, retaining: audioFiles), targetID: target?.id)
            }

            if !failures.isEmpty { importError = failures.joined(separator: "\n\n") }
        }
    }

    private var confirmableAudiobookID: UUID? {
        guard canUseLibraryCommands, !audiobookHandoff.readerHasModal(for: selectedBook?.id), !processingFileOpen,
              audiobookHandoff.request == nil, let book = selectedBook,
              audiobookHandoff.targetID == book.id,
              alignment.canBeginBookFileOperation(for: book.id) else { return nil }
        return audiobookHandoff.pending?.id
    }

    private func audiobookConfirmationMessage(_ request: IncomingAudiobook) -> String {
        let title = selectedBook?.title ?? ""
        let prompt = request.urls.count > 1
            ? "Stitch these files into one audiobook for “\(title)”?"
            : "Attach this audiobook to “\(title)”?"
        let sources = request.urls.enumerated().map { index, url in
            request.urls.count > 1 ? "\(index + 1). \(url.lastPathComponent)" : url.lastPathComponent
        }
        let replacement = selectedBook?.audiobookFileURL == nil ? [] : ["This replaces the current audiobook and its sync."]
        return ([prompt] + sources + replacement).joined(separator: "\n")
    }

    private func audiobookDestinationBar(for request: IncomingAudiobook) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "headphones")
            VStack(alignment: .leading, spacing: 2) {
                Text(audiobookHandoff.targetID == nil
                     ? "Open the matching ebook to attach the audiobook."
                     : "Audiobook ready to attach when the reader is available.")
                    .font(.callout.weight(.medium))
                Text(request.urls.map(\.lastPathComponent).joined(separator: ", "))
                    .font(.caption)
                    .lineLimit(1)
            }
            Spacer()
            Button("Cancel") { audiobookHandoff.consume(id: request.id) }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .foregroundStyle(theme.ink)
        .background(theme.canvasCool)
    }
    #endif

    /// "Try it with a demo book": install the bundled epub + m4b +
    /// pre-baked alignment trio (word-follow live immediately, zero model
    /// download) — or just open the copy a previous tap installed.
    private func openDemoBook() {
        if let uuid = UUID(uuidString: demoBookID),
           let existing = modelContext.book(withID: uuid) {
            selectedBook = existing
            return
        }
        guard let epub = Bundle.main.url(forResource: "demo-book", withExtension: "epub"),
              let audio = Bundle.main.url(forResource: "demo-book", withExtension: "m4b"),
              let alignmentMap = Bundle.main.url(forResource: "demo-alignment", withExtension: "json") else {
            importError = "The demo book isn't bundled in this build."
            return
        }
        importing = true
        Task { @MainActor in
            defer { importing = false }
            do {
                let service = ImportService(modelContext: modelContext)
                let book = try await service.installDemoBook(epub: epub, audio: audio, alignment: alignmentMap)
                demoBookID = book.id.uuidString
                selectedBook = book
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    #if !targetEnvironment(macCatalyst)
    private func handleOpenURL(_ url: URL) {
        guard AudiobookFormat.isAudioFile(url) else {
            importBook(at: url)
            return
        }
        do {
            try AudiobookFormat.validateExtension(url)
            importError = "To attach this audiobook, open its ebook and tap “Attach…”."
        } catch {
            importError = error.localizedDescription
        }
    }
    #endif

    private var preparesRemovalExport: Bool { removalExportBookID != nil && removalDocument == nil }

    #if DEBUG && targetEnvironment(simulator)
    private static func showsDocumentPicker() -> Bool {
        let roots = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
        return roots.contains { root in
            var presented = root.presentedViewController
            while let controller = presented {
                if controller is UIDocumentPickerViewController { return true }
                presented = controller.presentedViewController
            }
            return false
        }
    }
    #endif

    private func withRemovalPresentation<Content: View>(_ content: Content) -> some View {
        let preparing = preparesRemovalExport
        return content
            .allowsHitTesting(!preparing)
            .overlay {
                if preparing {
                    ProgressView("Preparing export…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            // Tells a UI test when its alert was raised behind the exporter.
            .overlay(alignment: .bottomLeading) {
                if removalTestAlerts > 0 {
                    Text("Test alerts \(removalTestAlerts)")
                        .font(.caption2)
                        .opacity(0.05)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("removal.test.alerts.\(removalTestAlerts)")
                }
            }
            #endif
            .alert("Remove from Library?", isPresented: Binding(
                get: { removalConfirmation != nil },
                set: { if !$0 { removalConfirmation = nil } }
            ), presenting: removalConfirmation) { request in
                Button("Remove", role: .destructive) {
                    guard removalExportBookID == nil else { return }
                    if let book = modelContext.book(withID: request.bookID) { deleteBook(book) }
                }
                if let backup = request.backup {
                    Button(backup.buttonTitle) { exportBeforeRemoving(request.bookID, backup: backup) }
                        .disabled(removalExportBookID != nil)
                }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                if ICloudSync.shared.isEnabled && request.didExport {
                    Text("Export saved. Remove “\(request.title)” from this device, iCloud and other synced devices?")
                } else if ICloudSync.shared.isEnabled {
                    Text("“\(request.title)” will be removed from this device, iCloud and other synced devices.")
                } else if request.didExport {
                    Text("Export saved. Remove “\(request.title)” from your library?")
                } else {
                    Text("“\(request.title)” will be removed from this device.")
                }
            }
            .onChange(of: showsOtherLibraryPresentation) { _, _ in presentRemovalExporterIfReady() }
            .fileExporter(
                isPresented: $showRemovalExporter,
                document: removalDocument,
                contentTypes: [.json],
                defaultFilename: removalDocument?.fileName
            ) { @Sendable result in
                Task { @MainActor in finishRemovalExport(result) }
            } onCancellation: { @Sendable in
                Task { @MainActor in finishRemovalExport(nil) }
            }
            .alert("Export failed", isPresented: Binding(
                get: { removalExportError != nil },
                set: { if !$0 { removalExportError = nil } }
            )) {
                Button("OK", role: .cancel) { removalExportError = nil }
            } message: {
                Text(removalExportError ?? "")
            }
    }

    private func exportBeforeRemoving(_ bookID: UUID, backup: LibraryBookRemoval.Backup) {
        guard removalExportBookID == nil, let book = modelContext.book(withID: bookID) else { return }
        guard alignment.beginBookFileOperation(for: bookID) else {
            removalExportError = "Wait for this book’s current audio or sync operation to finish."
            return
        }
        removalExportBookID = bookID
        if audio.loadedBookID == bookID { audio.checkpointPlayingProgress() }
        Task { @MainActor in
            defer { alignment.endBookFileOperation(for: bookID) }
            do {
                #if DEBUG && targetEnvironment(simulator)
                let test = ProcessInfo.processInfo.environment["ECHOLEAF_TEST_REMOVAL_EXPORT"]
                if test == "slow" { try? await Task.sleep(for: .seconds(4)) }
                #endif
                removalDocument = try await backup.document(for: book)
                #if DEBUG && targetEnvironment(simulator)
                // Stands in for an alert that comes up while the export is
                // prepared, such as a file opened from another app.
                if test == "interrupted" { importError = "A test alert came up during the export." }
                if test == "alertWhileShown" {
                    Task { @MainActor in
                        // A second after the exporter is on screen.
                        var waits = 0
                        while !Self.showsDocumentPicker(), waits < 100 {
                            waits += 1
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        try? await Task.sleep(for: .seconds(1))
                        importError = "A test alert came up over the export."
                        removalTestAlerts += 1
                    }
                }
                #endif
                presentRemovalExporterIfReady()
            } catch {
                finishRemovalExport(.failure(error))
            }
        }
    }

    /// Not the whole export: an alert raised while the document is prepared
    /// must show first, or it and the exporter wait for each other.
    private var showsRemovalPresentation: Bool {
        removalExporterOpened || removalConfirmation != nil || removalExportError != nil
    }

    /// SwiftUI drops an exporter asked for while another alert or sheet is
    /// up, and then calls neither handler: ask only once nothing else shows.
    /// Once up, the exporter stays up; alerts wait behind it.
    private func presentRemovalExporterIfReady() {
        guard removalDocument != nil, !showRemovalExporter, !showsOtherLibraryPresentation else { return }
        removalExporterOpened = true
        showRemovalExporter = true
    }

    private func finishRemovalExport(_ result: Result<URL, any Error>?) {
        let bookID = removalExportBookID
        removalExportBookID = nil
        removalDocument = nil
        showRemovalExporter = false
        removalExporterOpened = false
        switch result {
        case .success:
            if let bookID, let book = modelContext.book(withID: bookID) {
                removalConfirmation = LibraryBookRemoval(book: book, didExport: true)
            }
        case .failure(let error):
            removalExportError = error.localizedDescription
        case nil:
            break
        }
    }

    private func deleteBook(_ book: Book) {
        let bookID = book.id
        guard !alignment.hasBookFileOperation(for: bookID) else {
            importError = "Wait for this book’s audiobook or sync backup operation to finish before removing it."
            return
        }
        if selectedBook == book {
            selectedBook = nil
            lastOpenedBookID = ""
        }
        // A WhisperKit job for a deleted book would otherwise grind on for
        // up to half an hour, then fail into a global error alert — while
        // blocking the single alignment slot the whole time.
        if alignment.isRunning(for: bookID) {
            alignment.cancel()
        }
        // If the shared engine is playing this book, stop it — its file is
        // about to be deleted out from under the player.
        audio.unload(ifBookID: bookID)
        let service = ImportService(modelContext: modelContext)
        do {
            try service.deleteBook(book)
            ICloudSync.shared.removed(bookID)
            alignment.alignmentFileChanged(for: bookID)
            #if os(iOS) && !targetEnvironment(macCatalyst)
            watchTransfers?.attachmentChanged(for: bookID)
            #endif
        } catch {
            importError = "Couldn't remove the book: \(error.localizedDescription)"
        }
    }

    private enum BookRestoreTrigger {
        case inactive, activation, shortcut
    }

    private var bookRestoreTrigger: BookRestoreTrigger {
        guard scenePhase == .active else { return .inactive }
        return resumeBookRouter.isPending ? .shortcut : .activation
    }

    private func restoreBookForActiveScene() {
        guard scenePhase == .active else { return }
        if resumeLastBookIfRequested() { return }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if !didRestoreInitialBook || didEnterBackground {
            didEnterBackground = false
            if restoreCarPlayBookIfNeeded() {
                didRestoreInitialBook = true
                return
            }
        }
        #endif
        guard !didRestoreInitialBook else { return }
        didRestoreInitialBook = true
        if selectedBook == nil { selectedBook = lastOpenedBook }
    }

    private var lastOpenedBook: Book? {
        guard let id = UUID(uuidString: lastOpenedBookID) else { return nil }
        return modelContext.book(withID: id)
    }

    private func resumeLastBookIfRequested() -> Bool {
        guard resumeBookRouter.handleActiveScene(audio: audio, lastBook: { lastOpenedBook }, open: { book in
            if selectedBook?.id != book.id { selectedBook = book }
        }) else { return false }
        didRestoreInitialBook = true
        #if os(iOS) && !targetEnvironment(macCatalyst)
        didEnterBackground = false
        #endif
        return true
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @discardableResult
    private func restoreCarPlayBookIfNeeded() -> Bool {
        guard let id = audio.pendingCarPlayBookID,
              let book = modelContext.book(withID: id) else { return false }
        selectedBook = book
        audio.finishCarPlayHandoff()
        return true
    }
    #endif
}

#if targetEnvironment(macCatalyst)
private struct MacLibraryHover: ViewModifier {
    @Environment(\.appTheme) private var theme
    let cornerRadius: CGFloat
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isHovering {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(theme.accent.opacity(0.65), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .onHover { isHovering = $0 }
    }
}
#endif

/// Now-playing bar pinned to the bottom of the library. Tapping the bar opens
/// the playing book; the trailing button toggles play/pause. Scoped as its
/// own view so reading `engine.state` re-renders only this strip, not the
/// whole grid. No live scrubber here, so it doesn't subscribe to the 30 Hz
/// `currentTime` tick.
private struct LibraryMiniPlayer: View {
    @Environment(\.appTheme) private var theme
    let title: String
    let author: String
    let coverData: Data?
    var engine: AudioEngine
    let onOpen: () -> Void

    private var isPlaying: Bool { engine.state == .playing }

    var body: some View {
        HStack(spacing: 12) {
            cover
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(author)
                    .font(.system(size: 11, design: .serif))
                    .italic()
                    .foregroundStyle(theme.inkMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                if isPlaying { engine.pause() } else { try? engine.play() }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.onAccent)
                    .frame(width: 38, height: 38)
                    .background(theme.accent)
                    .clipShape(Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(theme.readerPalette.map { AnyShapeStyle($0.chrome) } ?? AnyShapeStyle(.ultraThinMaterial))
        .overlay(Rectangle().fill(theme.hairline).frame(height: 1), alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
    }

    @ViewBuilder
    private var cover: some View {
        if let coverData, let image = Image(platformData: coverData) {
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(theme.canvasDeep)
                .frame(width: 38, height: 38)
                .overlay(
                    Image(systemName: "headphones")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.inkMuted)
                )
        }
    }
}

/// Reading progress and last-read copy shared by the Continue card and grid.
@MainActor
private enum BookProgressDisplay {
    static let relative = RelativeDateTimeFormatter()

    static func fraction(of book: Book) -> Double? {
        guard let progress = book.progress, let index = progress.bookWordIndex,
              let count = progress.bookWordCount, count > 0 else { return nil }
        return min(1, max(0, Double(index) / Double(count)))
    }

    static func lastReadLabel(of book: Book) -> String? {
        guard let date = book.progress?.lastReadAt else { return nil }
        let now = Date.now
        if abs(now.timeIntervalSince(date)) < 60 { return "Just now" }
        return relative.localizedString(for: date, relativeTo: now)
    }

    /// 2 pt accent bar along a cover's bottom edge.
    @ViewBuilder
    static func hairline(for book: Book, accent: Color) -> some View {
        if let fraction = fraction(of: book), fraction > 0 {
            GeometryReader { geo in
                Rectangle()
                    .fill(accent)
                    .frame(width: max(2, geo.size.width * fraction))
            }
            .frame(height: 2)
            .padding(.horizontal, 2)   // stay inside the cover's 4 pt corner radius
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    static func detail(for book: Book) -> some View {
        let lastRead = lastReadLabel(of: book)
        if let percent = book.progress?.readingPercent {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    percentLabel(percent)
                    if let lastRead {
                        Text("·").accessibilityHidden(true)
                        Text(lastRead)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    percentLabel(percent)
                    if let lastRead { Text(lastRead) }
                }
            }
        } else if let lastRead {
            Text(lastRead)
        }
    }

    private static func percentLabel(_ percent: Int) -> some View {
        Text(Double(percent) / 100, format: .percent.precision(.fractionLength(0)))
            .monospacedDigit()
            .fixedSize()
            .accessibilityLabel("\(percent) percent read")
    }
}

/// Resume-first hero: the most recently read book, one tap back into it.
/// Opening is all it does — NO autoplay, the reader deliberately restores
/// paused.
struct ContinueCard: View {
    @Environment(\.appTheme) private var theme
    let book: Book
    let onOpen: () -> Void

    var body: some View {
        if book.isInLibrary { content }
    }

    private var content: some View {
        Button(action: onOpen) {
            HStack(spacing: 14) {
                cover
                VStack(alignment: .leading, spacing: 3) {
                    Text("Continue")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.2)
                        .textCase(.uppercase)
                        .foregroundStyle(theme.accent)
                    Text(book.title)
                        .font(.system(size: 16, design: .serif))
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    BookProgressDisplay.detail(for: book)
                        .font(.system(.caption, design: .serif))
                        .foregroundStyle(theme.inkMuted)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.forward.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(theme.accent)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.canvasCool)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(theme.hairline, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cover: some View {
        Group {
            if let data = book.coverImageData, let image = Image(platformData: data) {
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(theme.canvasDeep)
                    .overlay(
                        Image(systemName: "book.closed")
                            .font(.system(size: 16))
                            .foregroundStyle(theme.inkMuted)
                    )
            }
        }
        .frame(width: 44, height: 66)
        .overlay(alignment: .bottom) { BookProgressDisplay.hairline(for: book, accent: theme.accent) }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

struct BookCard: View {
    @Environment(\.appTheme) private var theme
    let book: Book

    var body: some View {
        if book.isInLibrary { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
                .overlay(alignment: .bottom) {
                    BookProgressDisplay.hairline(for: book, accent: theme.accent)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.system(size: 14, design: .serif))
                    .fontWeight(.medium)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                Text(book.author)
                    .font(.system(size: 11, design: .serif))
                    .italic()
                    .foregroundStyle(theme.inkMuted)
                    .lineLimit(1)
                if book.progress != nil {
                    BookProgressDisplay.detail(for: book)
                        .font(.caption2)
                        .foregroundStyle(theme.inkMuted)
                        .padding(.top, 2)
                }
                if book.audiobookFileURL == nil {
                    Text("NO AUDIO")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(theme.inkMuted)
                        .padding(.top, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let data = book.coverImageData, let image = Image(platformData: data) {
            Color.clear
                .aspectRatio(2.0/3.0, contentMode: .fit)
                .overlay { image.resizable().scaledToFill().allowsHitTesting(false) }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
        } else {
            generatedCover
        }
    }

    private var generatedCover: some View {
        // Stable FNV-1a, not `hashValue`: String hashing is seeded per
        // process, so placeholder cover colors reshuffled every launch (and
        // `abs(Int.min)` traps, however unlikely).
        let digest = book.title.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        let hue = Double(digest % 360)
        let colors = theme.readerPalette.map { [$0.chrome, $0.paper] } ?? [
            Color(hue: hue / 360, saturation: 0.35, brightness: 0.45),
            Color(hue: hue / 360, saturation: 0.45, brightness: 0.30)
        ]
        return GeometryReader { [title = book.title, author = book.author] geo in
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.system(size: 14, design: .serif))
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.readerPalette?.ink ?? Color.white.opacity(0.95))
                        .lineLimit(3)
                    Spacer()
                    Text(author)
                        .font(.system(size: 9, design: .serif))
                        .italic()
                        .foregroundStyle(theme.readerPalette?.muted ?? Color.white.opacity(0.75))
                        .lineLimit(1)
                }
                .padding(14)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .aspectRatio(2.0/3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
    }
}

/// Empty-library state for iOS, modeled on `Screens.html`. Ghost shelf of
/// dashed silhouettes, headline, supporting prose, and a saddle-accent
/// "Import a book" CTA.
private struct LibraryEmptyState: View {
    @Environment(\.appTheme) private var theme
    let showsImport: Bool
    let onImport: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                ghostShelf
                    .padding(.top, 60)
                Text("Your library is quiet.")
                    .font(.system(size: 24, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.ink)
                Text("Import an ebook to start reading. If you have its audiobook, attach it in the reader and sync the audio to the text on this device.")
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(theme.inkSoft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                if showsImport { LibraryImportButton(onImport: onImport) }
                Spacer(minLength: 60)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var ghostShelf: some View {
        ViewThatFits(in: .horizontal) {
            ghostCovers(count: 4)
            ghostCovers(count: 3)
            ghostCovers(count: 2)
        }
    }

    private func ghostCovers(count: Int) -> some View {
        HStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 3)
                    .stroke(theme.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(theme.canvasCool)
                    )
                    .frame(width: 70, height: 96)
                    .opacity(0.45 + Double(i) * 0.05)
            }
        }
    }
}

private struct LibraryImportButton: View {
    @Environment(\.appTheme) private var theme
    let onImport: () -> Void

    var body: some View {
        Button(action: onImport) {
            Text("Import a book")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.onAccent)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(theme.accent)
                .clipShape(Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

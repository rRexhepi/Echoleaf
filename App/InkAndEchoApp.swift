import SwiftUI
import SwiftData
import InkAndEchoCore

@main
struct InkAndEchoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    /// One alignment job per app session. Outlives any single `ReaderView`
    /// so backing out of a book mid-alignment doesn't cancel the work or
    /// hide its progress.
    @State private var alignment: AlignmentCoordinator
    /// Both the SwiftUI window and the CarPlay scene can launch first.
    static let audio = AudioCoordinator()
    @State private var tipJar = TipJar()
    /// Drives the one-time "library was reset" notice. Set in `onAppear`
    /// from the static below, which `makeContainer()` fills only on the
    /// launch where recovery actually happened.
    @State private var showStoreRecoveryNotice = false

    static let container: ModelContainer = makeContainer()

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private let watchConnectivity: PhoneWatchConnectivity
    #endif

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["ECHOLEAF_TEST_RESET_READER_HINT"] != nil {
            UserDefaults.standard.removeObject(forKey: AppSettings.readerControlsHintShownKey)
        }
        #endif
        ReaderPreferences.migrateIfNeeded()
        AppAppearancePreference.migrate(in: .standard)
        let alignment = AlignmentCoordinator()
        _alignment = State(initialValue: alignment)
        ICloudSync.shared.connect(context: Self.container.mainContext, alignment: alignment, audio: Self.audio)
        #if os(iOS) && !targetEnvironment(macCatalyst)
        watchConnectivity = PhoneWatchConnectivity(
            audio: Self.audio, alignment: alignment, context: Self.container.mainContext
        )
        #endif
    }

    /// Where `makeContainer()` parked the unopenable store this launch, if it
    /// had to. Static because recovery runs before any view exists.
    private static var storeRecoveryBackupURL: URL?

    var body: some Scene {
        WindowGroup("Echoleaf") {
            AppAppearance {
                librarySceneContent
                    .onAppear {
                        showStoreRecoveryNotice = Self.storeRecoveryBackupURL != nil
                    }
                    .sheet(isPresented: $showStoreRecoveryNotice) {
                        if let url = Self.storeRecoveryBackupURL {
                            StoreRecoveryNotice(backupURL: url)
                        }
                    }
            }
        }
        .modelContainer(Self.container)
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Aggregate all windows. A background iPad window must not
            // suspend a sync that belongs to another foreground window.
            if phase != .inactive { ICloudSync.shared.setBackgrounded(phase == .background) }
        }
        #if targetEnvironment(macCatalyst)
        // .contentMinSize caps the Catalyst window at the default size. Sizing
        // by content takes both limits from the root frame instead.
        .windowResizability(.contentSize)
        .commands { MacCommands() }
        #else
        .commands { IPadSettingsCommands() }
        #endif
    }

    @ViewBuilder
    private var librarySceneContent: some View {
        #if targetEnvironment(macCatalyst)
        MacFileOpenWindow { libraryContent }
        #elseif os(iOS)
        if #available(iOS 27.1, *) {
            DuoCoverScene(content: libraryContent)
        } else {
            libraryContent
        }
        #else
        libraryContent
        #endif
    }

    @ViewBuilder
    private var libraryContent: some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        migratedLibrary
            .environment(watchConnectivity.transfers)
            .modifier(PhoneWatchTransferSheet(transfers: watchConnectivity.transfers))
        #else
        migratedLibrary
        #endif
    }

    private var migratedLibrary: some View {
        MigrationGate {
            LibraryView(alignment: alignment, audio: Self.audio)
                .environment(alignment as AlignmentCoordinator?)
                .environment(Self.audio)
                .environment(tipJar)
        }
    }

    /// The only place a ModelContainer is constructed. Versioned with a
    /// lightweight migration plan,
    /// and a recovery path: the `.modelContainer(for:)` modifier fatalErrors
    /// on any container failure, which turns one bad migration into a
    /// permanent crash loop where delete-and-reinstall is the only way out.
    /// Here a failed open moves the store aside (kept as a timestamped
    /// backup, never silently destroyed) and starts fresh.
    private static func makeContainer() -> ModelContainer {
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        #if DEBUG && targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["ECHOLEAF_TEST_PROGRESS_LIBRARY"], let id = UUID(uuidString: test) {
            do { return try makeProgressTestContainer(schema: schema, id: id) }
            catch { fatalError("Cannot seed the reading progress UI test: \(error)") }
        }
        #endif
        do {
            return try ModelContainer(
                for: schema,
                migrationPlan: InkAndEchoMigrationPlan.self,
                configurations: [ModelConfiguration(schema: schema, cloudKitDatabase: .none)]
            )
        } catch {
            print("InkAndEcho: store open failed (\(error)); backing up store and starting fresh.")
            storeRecoveryBackupURL = backUpDefaultStore()
            do {
                return try ModelContainer(
                    for: schema,
                    migrationPlan: InkAndEchoMigrationPlan.self,
                    configurations: [ModelConfiguration(schema: schema, cloudKitDatabase: .none)]
                )
            } catch {
                fatalError("InkAndEcho: unrecoverable SwiftData failure: \(error)")
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func makeProgressTestContainer(schema: Schema, id: UUID) throws -> ModelContainer {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("progress-ui-\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"),
                                               cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        if try context.fetchCount(FetchDescriptor<Book>()) == 0 {
            let bundle = Bundle.main
            let a = directory.appendingPathComponent("Harbor Lanterns.epub")
            guard let encoded = ProcessInfo.processInfo.environment["ECHOLEAF_TEST_PROGRESS_EPUB"],
                  let epub = Data(base64Encoded: encoded),
                  let demo = bundle.url(forResource: "demo-book", withExtension: "epub"),
                  let audio = bundle.url(forResource: "demo-book", withExtension: "m4b") else {
                throw CocoaError(.fileNoSuchFile)
            }
            try epub.write(to: a, options: .atomic)
            context.insert(Book(title: "Harbor Lanterns", author: "Clara Finch", ebookFileURL: a, audiobookFileURL: audio))
            let giant = Book(title: "The Selfish Giant", author: "Oscar Wilde", ebookFileURL: demo, audiobookFileURL: audio)
            // Lets a UI test reach the sync backup export without aligning.
            if ProcessInfo.processInfo.environment["ECHOLEAF_TEST_PROGRESS_ALIGNED"] != nil {
                giant.alignmentMapURL = bundle.url(forResource: "demo-alignment", withExtension: "json")
            }
            context.insert(giant)
            try context.save()
        }
        return container
    }
    #endif

    /// Move `default.store` (+ -shm/-wal sidecars) to timestamped backups so
    /// a fresh store can be created without destroying the user's data.
    /// Returns the main store's backup URL for the recovery notice's
    /// ShareLink — Application Support is unreachable on iOS, so the share
    /// sheet is the user's only path to the file.
    private static func backUpDefaultStore() -> URL? {
        let fm = FileManager.default
        guard let support = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let stamp = Int(Date.now.timeIntervalSince1970)
        var backupURL: URL?
        for suffix in ["", "-shm", "-wal"] {
            let src = support.appendingPathComponent("default.store\(suffix)")
            let dst = support.appendingPathComponent("default.store.backup-\(stamp)\(suffix)")
            if (try? fm.moveItem(at: src, to: dst)) != nil, suffix.isEmpty {
                backupURL = dst
            }
        }
        return backupURL
    }
}

#if targetEnvironment(macCatalyst)
private struct MacFileOpenWindow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var fileOpenRouter = MacFileOpenRouter()

    var body: some View {
        content()
            .environment(fileOpenRouter)
            .onOpenURL { fileOpenRouter.send($0) }
            .frame(
                minWidth: MacWindowChrome.minimumSize.width, maxWidth: .infinity,
                minHeight: MacWindowChrome.minimumSize.height, maxHeight: .infinity
            )
    }
}
#endif

/// One-time notice after `makeContainer()` reset an unopenable store. The
/// old behavior was silent: annotations and positions vanished with no
/// acknowledgment that a backup even exists.
private struct StoreRecoveryNotice: View {
    let backupURL: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.accent)
                .padding(.top, 32)
            Text("Your library was reset")
                .font(.system(.title3, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(theme.ink)
            Text("The library database couldn't be opened, so a fresh one was created. Book and audio files are untouched, but annotations and reading positions from the old database live in a backup file — save it somewhere safe if you want to attempt recovery.")
                .font(.system(.callout, design: .serif))
                .foregroundStyle(theme.inkSoft)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            ShareLink(item: backupURL) {
                Label("Save backup file…", systemImage: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(theme.accent)
                    .foregroundStyle(theme.onAccent)
                    .clipShape(Capsule())
            }
            .padding(.top, 6)
            Button("Continue") { dismiss() }
                .font(.system(size: 14))
                .foregroundStyle(theme.inkMuted)
                .padding(.bottom, 28)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(theme.canvas)
        .appPresentationSurface(theme)
        .presentationDetents([.medium])
    }
}

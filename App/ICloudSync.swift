import Foundation
import SwiftData
import SwiftUI

/// FileManager's identity is an opaque, copyable NSCoding token. Archive
/// locally and compare with isEqual, never a hash or a description. The
/// token is immutable and is only messaged for equality across threads.
private final class CloudAccount: @unchecked Sendable {
    typealias Identity = @Sendable () -> NSObject?
    let token: NSObject
    let identity: Identity
    private let lock = NSLock()
    private var cancelled = false

    init(token: NSObject, identity: @escaping Identity) {
        self.token = token
        self.identity = identity
    }

    var current: Bool {
        guard !lock.withLock({ cancelled }), let now = identity() else { return false }
        return token.isEqual(now)
    }

    func cancel() { lock.withLock { cancelled = true } }

    func matches(_ data: Data) -> Bool {
        // A class cluster can archive an inline object and decode another
        // concrete subclass. Restrict decoding to the public coding class.
        // Older opaque tokens are only guaranteed to support NSCoding.
        guard let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return false }
        let codingClass: AnyClass = token.classForKeyedArchiver ?? token.classForCoder
        guard codingClass != NSObject.self else { return false }
        decoder.requiresSecureCoding = (codingClass as? NSSecureCoding.Type)?.supportsSecureCoding == true
        defer { decoder.finishDecoding() }
        guard let prior = decoder.decodeObject(of: [codingClass], forKey: NSKeyedArchiveRootObjectKey),
              decoder.error == nil else {
            return false
        }
        return token.isEqual(prior)
    }
}

@MainActor
@Observable
final class ICloudSync {
    static let shared = ICloudSync()
    private static let enabledKey = "inkandecho.iCloud.enabled"

    private(set) var isEnabled = false
    private(set) var isRunning = false
    private(set) var message: String?
    private(set) var lastCheck: Date?
    var audioChanged: (UUID) -> Void = { _ in }

    private struct Grant: Codable {
        let writer: UUID
        let token: Data
    }

    private let defaults: UserDefaults
    private let storage: URL
    private let identity: @Sendable () -> NSObject?
    private let locate: @Sendable () -> URL?
    private var grant: Grant?
    private var account: CloudAccount?
    private var engine: ICloudEngine?
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var work: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private(set) var scheduledFor: ContinuousClock.Instant?
    private var requested: ContinuousClock.Instant?
    private var backgrounded = false
    private var coordination: CloudCoordination?
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private let backgroundTask: BackgroundTask
    private var grantURL: URL { storage.appendingPathComponent("account.json") }

    @MainActor
    struct BackgroundTask {
        typealias Expiration = @MainActor @Sendable () -> Void
        var begin: (@escaping Expiration) -> UIBackgroundTaskIdentifier = { expire in
            #if targetEnvironment(macCatalyst)
            .invalid
            #else
            UIApplication.shared.beginBackgroundTask(withName: "Echoleaf iCloud Sync", expirationHandler: expire)
            #endif
        }
        var end: (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }
    }

    init(defaults: UserDefaults = .standard,
         storage: URL = URL.applicationSupportDirectory.appendingPathComponent("InkAndEcho/Drive", isDirectory: true),
         backgroundTask: BackgroundTask = .init(),
         identity: @escaping @Sendable () -> NSObject? = { FileManager.default.ubiquityIdentityToken as? NSObject },
         locate: @escaping @Sendable () -> URL? = {
             FileManager.default.url(forUbiquityContainerIdentifier: "iCloud.com.rexhep.InkAndEcho")
         }) {
        self.defaults = defaults
        self.storage = storage
        self.backgroundTask = backgroundTask
        self.identity = identity
        self.locate = locate
        grant = (try? Data(contentsOf: grantURL)).flatMap { try? JSONDecoder().decode(Grant.self, from: $0) }
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        if let grant, let token = identity() {
            let account = CloudAccount(token: token, identity: identity)
            if account.matches(grant.token) {
                self.account = account
                isEnabled = true
                return
            }
        }
        disable(.accountChanged)
    }

    func connect(context: ModelContext, alignment: AlignmentCoordinator, audio: AudioCoordinator) {
        guard engine == nil else { return }
        let engine = ICloudEngine(context: context, books: storage.deletingLastPathComponent().appendingPathComponent("Books"),
                                  defaults: defaults, alignment: alignment, audio: audio)
        engine.audioChanged = { [weak self] id in self?.audioChanged(id) }
        audio.playbackStopped = { [weak self] in self?.changed(playing: false) }
        self.engine = engine
        // Finish or roll back local transactions on launch, even after
        // sign-out or a switch to another writer. This never opens Drive.
        do {
            if FileManager.default.fileExists(atPath: storage.path) {
                for ledger in try FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)
                    where UUID(uuidString: ledger.lastPathComponent) != nil {
                    try CloudJournal.recover(ledger: ledger, books: engine.books, context: context)
                }
            }
        } catch {
            message = error.localizedDescription
        }
        start()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            disable(nil)
            return
        }
        if isEnabled {
            syncNow()
            return
        }
        guard let token = identity() else {
            message = CloudIssue.unavailable.localizedDescription
            return
        }
        do {
            let account = CloudAccount(token: token, identity: identity)
            // Never restore consent or a writer ID onto a second device
            // through an OS-level backup.
            var root = storage
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            if grant.map({ account.matches($0.token) }) != true {
                let data = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
                let new = Grant(writer: UUID(), token: data)
                try JSONEncoder().encode(new).write(to: grantURL, options: .atomic)
                grant = new
            }
            guard account.current else { throw CloudIssue.accountChanged }
            self.account = account
            defaults.set(true, forKey: Self.enabledKey)
            isEnabled = true
            message = nil
            start()
        } catch { message = error.localizedDescription }
    }

    private func disable(_ reason: CloudIssue?) {
        account?.cancel()
        isEnabled = false
        defaults.removeObject(forKey: Self.enabledKey)
        cancelSchedule()
        cancelWork()
        requested = nil
        query?.stop()
        query = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        account = nil
        message = reason?.localizedDescription
        lastCheck = nil
    }

    private func start() {
        guard isEnabled, engine != nil else { return }
        guard account?.current == true else { disable(.accountChanged); return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K ENDSWITH '.echo' OR %K ENDSWITH '.gone'",
                                      NSMetadataItemFSNameKey, NSMetadataItemFSNameKey)
        self.query = query
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: nil) {
            @Sendable [weak self] _ in
            Task { @MainActor in self?.syncNow() }
        })
        for name in [ModelContext.didSave, UserDefaults.didChangeNotification,
                     .NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor in self?.changed(playing: self?.engine?.audio.engine.state == .playing) }
            })
        }
        syncNow()
    }

    func reading(_ id: UUID?, window: UUID) {
        engine?.readers[window] = id
        if id == nil { changed(playing: false) }
    }

    func removed(_ id: UUID, in context: ModelContext) {
        guard isEnabled, let grant, let engine, engine.context === context else { return }
        guard account?.current == true else { disable(.accountChanged); return }
        engine.removed(id, writer: grant.writer)
        syncNow()
    }

    /// A short coalescing window for saves and playback checkpoints, plus
    /// periodic reconciliation for metadata events missed during suspension.
    func changed(playing: Bool) {
        guard isEnabled, !backgrounded else { return }
        // Repeated playback checkpoints never push a deadline back. A pause
        // or reader exit can still bring a batched checkpoint forward.
        let deadline = ContinuousClock.now + .seconds(playing ? 30 : 4)
        if let requested, requested <= deadline { return }
        requested = deadline
        if work == nil { schedule(at: deadline) }
    }

    private func cancelSchedule() {
        scheduled?.cancel()
        scheduled = nil
        scheduledFor = nil
    }

    private func schedule(at deadline: ContinuousClock.Instant) {
        if let scheduledFor, scheduledFor <= deadline { return }
        scheduled?.cancel()
        scheduledFor = deadline
        scheduled = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }

    func setBackgrounded(_ value: Bool) {
        guard !value || !backgrounded else { return }
        backgrounded = value
        if value {
            cancelSchedule()
            if work == nil, requested != nil {
                startPass(backgroundFlush: true)
            } else if assertion == .invalid {
                cancelWork()
            }
        } else {
            syncNow()
        }
    }

    private func cancelWork() {
        work?.cancel()
        coordination?.cancel()
    }

    private func endAssertion() {
        if assertion != .invalid {
            backgroundTask.end(assertion)
            assertion = .invalid
        }
    }

    func syncNow() {
        startPass(backgroundFlush: false)
    }

    private func startPass(backgroundFlush: Bool) {
        guard isEnabled, let grant, let account else { return }
        guard account.current else { disable(.accountChanged); return }
        guard let engine, !backgrounded || backgroundFlush else { return }
        #if !targetEnvironment(macCatalyst)
        guard backgroundFlush || UIApplication.shared.applicationState != .background else { return }
        #endif
        guard work == nil else { requested = .now; return }
        cancelSchedule()
        let access = CloudCoordination()
        coordination = access
        assertion = backgroundTask.begin { @MainActor @Sendable [weak self] in
            guard let self, self.coordination === access else { return }
            self.cancelWork()
            self.endAssertion()
        }
        guard !backgroundFlush || assertion != .invalid else {
            coordination = nil
            return
        }
        requested = nil
        isRunning = true
        work = Task {
            var retry = 60
            defer {
                work = nil
                isRunning = false
                coordination = nil
                endAssertion()
                if isEnabled && !backgrounded {
                    let next = ContinuousClock.now + .seconds(retry)
                    schedule(at: min(next, requested ?? next))
                }
            }
            do {
                guard let container = try await offMain({ [locate] in
                    try Task.checkCancellation()
                    return locate()
                }) else { throw CloudIssue.unavailable }
                let drive = CloudDrive(root: container.appendingPathComponent(CloudDrive.folder, isDirectory: true),
                                       ubiquitous: true, authorized: { account.current }, coordination: access)
                try drive.check()
                if let query, !query.isStarted { query.start() }
                if query?.isGathering == true {
                    // Let the provider discover existing records before the
                    // first export of preferences seeded by migrations.
                    message = "Checking iCloud Drive for existing books…"
                    retry = 10
                    return
                }
                let repo = CloudRepository(drive: drive, ledger: storage.appendingPathComponent(grant.writer.uuidString),
                                           writer: grant.writer)
                var report = try await engine.run(repo, discovered: discoveredFiles())
                try drive.check()
                // A foreground pass may have already captured its snapshot
                // before the last save. Share its assertion for one flush.
                if !backgroundFlush && backgrounded && requested != nil && assertion != .invalid {
                    requested = nil
                    report = try await engine.run(repo, discovered: discoveredFiles())
                }
                try drive.check()
                if let error = report.error {
                    message = error
                } else if report.waiting {
                    retry = 12
                    message = CloudIssue.pending.localizedDescription
                } else if report.deferred {
                    message = CloudIssue.busy.localizedDescription
                } else if report.uploading {
                    retry = 20
                    message = "Waiting for iCloud Drive to finish uploading."
                } else {
                    message = nil
                    lastCheck = .now
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !account.current { disable(.accountChanged) }
                else { message = error.localizedDescription }
            }
        }
    }

    private func discoveredFiles() -> Set<String> {
        guard let query else { return [] }
        query.disableUpdates()
        defer { query.enableUpdates() }
        var result: Set<String> = []
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().lastPathComponent == CloudDrive.folder else { continue }
            result.insert(CloudDrive.Index.name(url.lastPathComponent))
        }
        return result
    }
}

/// Protect the reader even when the presenting view disappears first.
struct CloudReaderPresence: ViewModifier {
    let bookID: UUID
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content.onAppear { ICloudSync.shared.reading(bookID, window: token) }
            .onDisappear { ICloudSync.shared.reading(nil, window: token) }
    }
}

struct ICloudSyncSection: View {
    private let sync = ICloudSync.shared
    @Environment(\.appTheme) private var theme

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) })) {
                Label("Sync with iCloud Drive", systemImage: "icloud")
            }
            .accessibilityIdentifier("icloud.enabled")
            if sync.isEnabled {
                HStack {
                    if sync.isRunning {
                        ProgressView()
                        Text("Syncing…")
                    } else if let date = sync.lastCheck {
                        Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                    Spacer()
                    Button(sync.message == nil ? "Sync Now" : "Retry") { sync.syncNow() }
                        .disabled(sync.isRunning)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("icloud.sync")
                }
                .font(.callout)
            }
            if let message = sync.message {
                Text(message).foregroundStyle(theme.secondary).font(.callout)
            }
        } header: {
            Text("Automatic backup & sync")
        } footer: {
            Text("Keep books, audiobooks, read-along timing, notes, places and settings in the current iCloud account. Other devices that turn this on download the library automatically. Large audiobooks use iCloud and device storage. Removing a book removes it from iCloud and synced devices. Turning sync off keeps both copies.")
        }
        .appListRows(theme)
    }
}

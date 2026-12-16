import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import InkAndEchoCore

/// One backup or restore at a time, from wherever it was started: the
/// Settings page or the Mac's File menu.
@MainActor
@Observable
final class LibraryBackupModel {
    enum Sheet: Identifiable {
        case choose(LibraryBackupService.Estimate, freeSpace: Int64?)
        case working(LibraryBackupProgress, restoring: Bool)
        case preview(LibraryBackupService.Preview)
        case finished(title: String, lines: [String])

        var id: String {
            switch self {
            case .choose: "choose"
            case .working(_, let restoring): restoring ? "restoring" : "backing-up"
            case .preview: "preview"
            case .finished: "finished"
            }
        }
    }

    var sheet: Sheet? {
        // A swipe down clears the sheet without `cancel()`: the picked
        // file's access ends then too, unless work is still using it.
        didSet { if sheet == nil, task == nil { endScope() } }
    }
    var exporting: LibraryBackupService.BackupResult?
    var showExporter = false
    var showImporter = false
    var failure: String?
    var pending: [PendingBackupItem] = []
    var lastBackup: Date?
    var includeFiles = false
    var restoreSettings = true
    var placesChoice: LibraryBackupMerge.PlacesChoice = .keepMine

    @ObservationIgnored private var task: Task<Void, Never>? {
        didSet { working = task != nil }
    }
    @ObservationIgnored private var scopedURL: URL?
    /// The picked file's security scope. Replaced in tests only.
    @ObservationIgnored var startScope: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
    @ObservationIgnored var stopScope: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    private var working = false

    init() {
        LibraryBackupActivity.shared.register(self)
    }

    /// This model has a backup or restore under way, a step waiting for the
    /// user included.
    var hasOwnWork: Bool { working || exporting != nil || showExporter || showImporter || sheet != nil }

    /// Busy here, or anywhere else: the Settings page and the Mac's File
    /// menu never run two at once.
    var isBusy: Bool { hasOwnWork || LibraryBackupActivity.shared.isBusy(except: self) }

    func refresh(_ service: LibraryBackupService) {
        pending = service.pending.all()
        lastBackup = service.lastBackup
    }

    // MARK: Back up

    func startBackup(_ service: LibraryBackupService) {
        guard !isBusy else { return }
        includeFiles = false
        sheet = .choose(service.estimate(), freeSpace: LibraryBackupService.freeSpace(at: FileManager.default.temporaryDirectory))
    }

    func backUp(_ service: LibraryBackupService) {
        let includeFiles = includeFiles
        sheet = .working(.init(fraction: 0, detail: "Getting ready…"), restoring: false)
        task = Task { [weak self, owner = self] in
            // The model lives as long as its work, so it stays counted as busy.
            defer { withExtendedLifetime(owner) {} }
            do {
                let result = try await service.makeBackup(includeFiles: includeFiles) { progress in
                    if case .working = self?.sheet { self?.sheet = .working(progress, restoring: false) }
                }
                guard let self else { return LibraryBackupService.discard(result) }
                self.task = nil
                self.sheet = nil
                self.exporting = result
                // The save panel opens once the progress sheet has gone.
                try? await Task.sleep(for: .milliseconds(450))
                self.showExporter = true
            } catch {
                self?.task = nil
                self?.sheet = nil
                if !(error is CancellationError) {
                    try? await Task.sleep(for: .milliseconds(450))
                    self?.failure = error.localizedDescription
                }
            }
        }
    }

    func finishExport(_ result: Result<URL, Error>?, service: LibraryBackupService) {
        guard let backup = exporting else { return }
        exporting = nil
        showExporter = false
        LibraryBackupService.discard(backup)
        switch result {
        case .success:
            service.recordBackup()
            refresh(service)
            let lines = Self.summary(of: backup)
            present(.finished(title: "Backup Saved", lines: lines))
        case .failure(let error):
            presentFailure(error.localizedDescription)
        case nil:
            break
        }
    }

    // Section 13 words, straight apostrophes.
    static let keepMyPlaces = "Keep my places here"
    static let useBackupsPlaces = "Use the backup's places"

    /// The choose sheet's warning when books and audio will not fit.
    static func spaceWarning(needed: Int64) -> String {
        LibraryBackupError.notEnoughSpace(needed: needed).localizedDescription
    }

    /// The backup end summary (FORMAT.md section 13).
    static func summary(of backup: LibraryBackupService.BackupResult) -> [String] {
        var lines = [backup.books == 1 ? "Backed up 1 book." : "Backed up \(backup.books) books."]
        if backup.notesNotBackedUp > 0 {
            lines.append(backup.notesNotBackedUp == 1
                ? "1 note could not be backed up." : "\(backup.notesNotBackedUp) notes could not be backed up.")
        }
        return lines + backup.skipped.map { "\($0.title): \($0.reason)" }
    }

    // MARK: Restore

    func startRestore() {
        guard !isBusy else { return }
        restoreSettings = true
        placesChoice = .keepMine
        showImporter = true
    }

    func picked(_ result: Result<URL, Error>, service: LibraryBackupService) {
        showImporter = false
        switch result {
        case .failure(let error):
            presentFailure(error.localizedDescription)
        case .success(let url):
            endScope()
            if startScope(url) { scopedURL = url }
            task = Task { [weak self, owner = self] in
                // The model lives as long as its work, so it stays counted as busy.
                defer { withExtendedLifetime(owner) {} }
                try? await Task.sleep(for: .milliseconds(450))
                self?.sheet = .working(.init(fraction: 0, detail: "Checking the backup…"), restoring: true)
                do {
                    let preview = try await service.preview(url) { progress in
                        if case .working = self?.sheet { self?.sheet = .working(progress, restoring: true) }
                    }
                    self?.task = nil
                    self?.sheet = .preview(preview)
                } catch {
                    self?.task = nil
                    self?.sheet = nil
                    self?.endScope()
                    if !(error is CancellationError) {
                        try? await Task.sleep(for: .milliseconds(450))
                        self?.failure = error.localizedDescription
                    }
                }
            }
        }
    }

    func restore(_ preview: LibraryBackupService.Preview, service: LibraryBackupService) {
        let settings = restoreSettings
        let places = placesChoice
        sheet = .working(.init(fraction: 0, detail: "Restoring…"), restoring: true)
        task = Task { [weak self, owner = self] in
            // The model lives as long as its work, so it stays counted as busy.
            defer { withExtendedLifetime(owner) {} }
            defer { self?.endScope() }
            do {
                let report = try await service.restore(preview, restoreSettings: settings, placesChoice: places) { progress in
                    if case .working = self?.sheet { self?.sheet = .working(progress, restoring: true) }
                }
                self?.task = nil
                self?.refresh(service)
                self?.sheet = .finished(title: "Restore Finished", lines: report.lines)
            } catch {
                self?.task = nil
                self?.refresh(service)
                self?.sheet = nil
                if !(error is CancellationError) {
                    try? await Task.sleep(for: .milliseconds(450))
                    self?.failure = error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        if case .preview = sheet { endScope() }
        if case .working = sheet {} else { sheet = nil }
    }

    func forget(_ item: PendingBackupItem, service: LibraryBackupService) {
        service.pending.remove(item)
        refresh(service)
    }

    func forgetAll(service: LibraryBackupService) {
        service.pending.removeAll()
        refresh(service)
    }

    private func present(_ next: Sheet) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            self?.sheet = next
        }
    }

    private func presentFailure(_ message: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            self?.failure = message
        }
    }

    private func endScope() {
        if let scopedURL { stopScope(scopedURL) }
        scopedURL = nil
    }
}

/// Every backup model, so a second backup or restore waits for the first.
@MainActor
@Observable
final class LibraryBackupActivity {
    static let shared = LibraryBackupActivity()

    private struct Entry {
        weak var model: LibraryBackupModel?
    }

    /// Not observed: a view's re-init makes a throwaway model, and that
    /// must not invalidate every view that reads `isBusy`. Each model's own
    /// state is still tracked when it is read.
    @ObservationIgnored private var models: [Entry] = []

    func register(_ model: LibraryBackupModel) {
        models.removeAll { $0.model == nil }
        models.append(Entry(model: model))
    }

    var hasWork: Bool { models.contains { $0.model?.hasOwnWork == true } }

    func isBusy(except model: LibraryBackupModel) -> Bool {
        models.contains { $0.model.map { $0 !== model && $0.hasOwnWork } ?? false }
    }
}

/// Attaches the backup sheets, the save panel and the file picker to a view.
struct LibraryBackupFlow: ViewModifier {
    @Bindable var model: LibraryBackupModel
    let service: LibraryBackupService
    @Environment(\.appTheme) private var theme

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.sheet) { sheet in
                LibraryBackupSheet(model: model, sheet: sheet, service: service)
                    .appPresentationSurface(theme)
                    .tint(theme.accent)
                    .interactiveDismissDisabled(isWorking(sheet))
            }
            // The staged file is moved where the user picks, never copied:
            // a backup with books and audio is not left twice on the device.
            .fileMover(isPresented: $model.showExporter, file: model.exporting?.stagedURL) { result in
                model.finishExport(result, service: service)
            } onCancellation: {
                model.finishExport(nil, service: service)
            }
            .fileImporter(isPresented: $model.showImporter, allowedContentTypes: [.echoleafLibraryBackup]) { result in
                model.picked(result, service: service)
            }
            .alert("Something Went Wrong", isPresented: Binding(
                get: { model.failure != nil },
                set: { if !$0 { model.failure = nil } }
            )) {
                Button("OK") { model.failure = nil }
            } message: {
                Text(model.failure ?? "")
            }
    }

    private func isWorking(_ sheet: LibraryBackupModel.Sheet) -> Bool {
        if case .working = sheet { return true }
        return false
    }
}

extension View {
    func libraryBackupFlow(_ model: LibraryBackupModel, service: LibraryBackupService) -> some View {
        modifier(LibraryBackupFlow(model: model, service: service))
    }
}

extension View {
    /// The flow only where `enabled`, so one page of a shared form hosts it.
    @ViewBuilder
    func libraryBackupFlow(_ model: LibraryBackupModel, service: LibraryBackupService, enabled: Bool) -> some View {
        if enabled { libraryBackupFlow(model, service: service) } else { self }
    }
}

/// Settings > Backup & Restore. The page's form hosts the flow.
struct LibraryBackupSections: View {
    @Bindable var model: LibraryBackupModel
    let service: LibraryBackupService
    @Environment(\.appTheme) private var theme

    var body: some View {
        Group {
            Section {
                Button {
                    model.startBackup(service)
                } label: {
                    Label("Back Up Library…", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("backup.backUp")
                Button {
                    model.startRestore()
                } label: {
                    Label("Restore from Backup…", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("backup.restore")
            } header: {
                Text("Manual backups")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(lastBackupLine)
                        .accessibilityIdentifier("backup.lastBackup")
                    Text("A backup keeps your books' sync, notes, highlights, bookmarks and places, and your settings. It goes only where you save it.")
                }
                .foregroundStyle(theme.secondary)
            }
            .disabled(model.isBusy)
            .appListRows(theme)

            if !model.pending.isEmpty {
                Section {
                    ForEach(model.pending, id: \.folder) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.entry.title)
                                Text(item.entry.stage == .waitingForEbook ? "Waiting for its book" : "Waiting for its audiobook")
                                    .font(.caption)
                                    .foregroundStyle(theme.secondary)
                            }
                            Spacer()
                            Button("Forget") { model.forget(item, service: service) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Forget \(item.entry.title)")
                        }
                    }
                    Button("Forget All", role: .destructive) { model.forgetAll(service: service) }
                } header: {
                    Text(model.pending.count == 1 ? "Waiting for their files: 1 book" : "Waiting for their files: \(model.pending.count) books")
                        .accessibilityIdentifier("backup.pendingHeader")
                } footer: {
                    Text("When you import one of these books, or attach its audiobook, its notes, place and sync are restored. Forget removes only the waiting data.")
                        .foregroundStyle(theme.secondary)
                }
                .appListRows(theme)
            }
        }
        .onAppear { model.refresh(service) }
    }

    private var lastBackupLine: String {
        guard let date = model.lastBackup else { return "No backup yet." }
        return "Last backup: \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// The sheet for each step: choose, progress, summary, end.
private struct LibraryBackupSheet: View {
    @Bindable var model: LibraryBackupModel
    let sheet: LibraryBackupModel.Sheet
    let service: LibraryBackupService
    @Environment(\.appTheme) private var theme

    var body: some View {
        NavigationStack {
            Form {
                switch sheet {
                case .choose(let estimate, let free):
                    choose(estimate, free: free)
                case .working(let progress, let restoring):
                    working(progress, restoring: restoring)
                case .preview(let preview):
                    summary(preview)
                case .finished(_, let lines):
                    Section {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                        }
                    }
                    .accessibilityIdentifier("backup.summary")
                    .appListRows(theme)
                }
            }
            .formStyle(.grouped)
            .appListSurface(theme)
            .appNavigationBar(theme)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .presentationDetents([.medium, .large])
        .frame(idealWidth: 520, idealHeight: 460)
    }

    private var title: String {
        switch sheet {
        case .choose: "Back Up Library"
        case .working(_, let restoring): restoring ? "Restoring" : "Backing Up"
        case .preview: "Restore Library"
        case .finished(let title, _): title
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        switch sheet {
        case .choose(let estimate, let free):
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.cancel() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Back Up") { model.backUp(service) }
                    .disabled(!fits(estimate, free: free))
                    .accessibilityIdentifier("backup.start")
            }
        case .working:
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.cancel() }
                    .accessibilityIdentifier("backup.cancel")
            }
        case .preview(let preview):
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.cancel() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Restore") { model.restore(preview, service: service) }
                    .accessibilityIdentifier("restore.confirm")
            }
        case .finished:
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { model.sheet = nil }
                    .accessibilityIdentifier("backup.done")
            }
        }
    }

    private func needed(_ estimate: LibraryBackupService.Estimate) -> Int64 {
        LibraryBackupBuilder.requiredSpace(for: estimate.dataBytes + estimate.filesBytes, temporaryCopy: true)
    }

    private func fits(_ estimate: LibraryBackupService.Estimate, free: Int64?) -> Bool {
        guard model.includeFiles, let free else { return true }
        return free >= needed(estimate)
    }

    @ViewBuilder
    private func choose(_ estimate: LibraryBackupService.Estimate, free: Int64?) -> some View {
        Section {
            Picker("What to back up", selection: $model.includeFiles) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library data (small)")
                    Text("About \(size(estimate.dataBytes)). Sync, notes, places and settings.")
                        .font(.caption).foregroundStyle(theme.secondary)
                }
                .tag(false)
                .accessibilityIdentifier("backup.choice.data")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library data plus book and audio files")
                    Text("About \(size(estimate.dataBytes + estimate.filesBytes)).")
                        .font(.caption).foregroundStyle(theme.secondary)
                }
                .tag(true)
                .accessibilityIdentifier("backup.choice.files")
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text(estimate.books == 1 ? "1 book" : "\(estimate.books) books")
        } footer: {
            if model.includeFiles, let free, free < needed(estimate) {
                Text(LibraryBackupModel.spaceWarning(needed: needed(estimate)))
                    .foregroundStyle(theme.warning)
            } else {
                Text("You choose where to save the backup next.")
                    .foregroundStyle(theme.secondary)
            }
        }
        .appListRows(theme)
    }

    @ViewBuilder
    private func working(_ progress: LibraryBackupProgress, restoring: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: min(1, max(0, progress.fraction)))
                    .tint(theme.accent)
                Text(progress.detail)
                    .font(.callout)
                    .foregroundStyle(theme.secondary)
                    .lineLimit(2)
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("backup.progress")
        } footer: {
            Text(restoring ? "Nothing on this device is removed." : "Cancel leaves nothing behind.")
                .foregroundStyle(theme.secondary)
        }
        .appListRows(theme)
    }

    @ViewBuilder
    private func summary(_ preview: LibraryBackupService.Preview) -> some View {
        Section {
            ForEach(Array(preview.summaryLines.enumerated()), id: \.offset) { _, line in
                Text(line)
            }
        } footer: {
            Text("Restoring adds to this library. Nothing on this device is removed.")
                .foregroundStyle(theme.secondary)
        }
        .accessibilityIdentifier("restore.summary")
        .appListRows(theme)

        if preview.settingsIncluded || preview.placesDiffer > 0 {
            Section {
                if preview.settingsIncluded {
                    Toggle("Also restore settings and themes", isOn: $model.restoreSettings)
                        .accessibilityIdentifier("restore.settings")
                }
                if preview.placesDiffer > 0 {
                    Picker("Places", selection: $model.placesChoice) {
                        Text(LibraryBackupModel.keepMyPlaces).tag(LibraryBackupMerge.PlacesChoice.keepMine)
                        Text(LibraryBackupModel.useBackupsPlaces).tag(LibraryBackupMerge.PlacesChoice.useBackup)
                    }
                    .accessibilityIdentifier("restore.places")
                }
            } footer: {
                if preview.placesDiffer > 0 {
                    Text(preview.placesDiffer == 1
                        ? "1 book is at a different place in the backup."
                        : "\(preview.placesDiffer) books are at a different place in the backup.")
                        .foregroundStyle(theme.secondary)
                }
            }
            .appListRows(theme)
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 1), countStyle: .file)
    }
}

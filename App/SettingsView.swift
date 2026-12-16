import SwiftUI
import SwiftData
import StoreKit
import InkAndEchoCore
import UIKit

enum SupportLinks {
    static let privacy = URL(string: "https://rrexhepi.github.io/echoleaf-app/privacy.html")!
    static let report = URL(string: "https://github.com/rRexhepi/echoleaf-app/issues")!
    static let email = URL(string: "mailto:rexhep.rexhepi.5@gmail.com?subject=Echoleaf%20feedback")!
}

/// Read-along granularity while an aligned audiobook narrates. Raw value
/// persists under `AppSettings.readAlongModeKey`; readers of the key default
/// through `AppSettings.initialReadAlongModeRaw()`, which migrates the old
/// build-14 bool (true → `.word`) without a write.
enum ReadAlongMode: String, CaseIterable, Identifiable {
    case off
    case word
    case sentence

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off:      return "Off"
        case .word:     return "Word"
        case .sentence: return "Sentence"
        }
    }
}

/// Persisted user preferences, backed by `@AppStorage`. Read these via
/// the property wrappers in any view; writes go straight to `UserDefaults`
/// and propagate through SwiftUI automatically.
enum AppSettings {
    static let hasCompletedOnboardingKey = "inkandecho.hasCompletedOnboarding"
    static let readerControlsHintShownKey = "inkandecho.readerControlsHintShown"
    static let animationsEnabledKey = "inkandecho.animationsEnabled"
    /// Color applied when the user taps / drags to highlight a word.
    static let defaultHighlightColorKey = "inkandecho.defaultHighlightColor"
    /// Legacy read-along bool (build ≤ 14) — superseded by `readAlongModeKey`,
    /// kept only as the migration source in `initialReadAlongModeRaw()`.
    static let wordHighlightingKey = "inkandecho.wordHighlighting"
    /// Read-along mode: `ReadAlongMode` raw value (off / word / sentence).
    static let readAlongModeKey = "inkandecho.readAlongMode"
    static let alignmentChoiceKey = "inkandecho.alignmentChoice"

    /// Default for every `readAlongModeKey` @AppStorage declaration.
    /// Read-along ships ON (word mode) — the device live-test passed, and
    /// onboarding already promises "the page follows the narrator", so a
    /// default-off install contradicted the app's own pitch. The legacy
    /// bool (build ≤ 14) still migrates when it was explicitly written:
    /// an upgrader who turned the old toggle off stays off, no
    /// write-migration either way.
    static func initialReadAlongModeRaw() -> String {
        guard let legacy = UserDefaults.standard.object(forKey: wordHighlightingKey) as? Bool else {
            return ReadAlongMode.word.rawValue
        }
        return legacy ? ReadAlongMode.word.rawValue : ReadAlongMode.off.rawValue
    }
    /// Keep the current audiobook playing when you open a different book,
    /// instead of switching the shared engine to the new one.
    static let backgroundAudioKey = "inkandecho.backgroundAudio"
    /// Last playback rate the user picked. A preference, not book state —
    /// re-applied by `AudioCoordinator.load` so a relaunch (fresh engine at
    /// 1×) resumes at the listener's speed. Same key on the Flutter build.
    static let playbackRateKey = "inkandecho.playbackRate"
    static func defaultHighlightColor() -> AnnotationColor {
        let raw = UserDefaults.standard.string(forKey: defaultHighlightColorKey) ?? AnnotationColor.amber.rawValue
        return AnnotationColor(rawValue: raw) ?? .amber
    }
}

private enum SettingsFolder: String, CaseIterable {
    case appearance
    case reading
    case audio
    case backup
    case support
    case about

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .reading: "Reading"
        case .audio: "Read-along & Audio"
        case .backup: "Backup & Restore"
        case .support: "Support"
        case .about: "About"
        }
    }

    var icon: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .reading: "book"
        case .audio: "headphones"
        case .backup: "externaldrive"
        case .support: "questionmark.circle"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(TipJar.self) private var tipJar
    @Environment(\.appTheme) private var appTheme
    @AppStorage(AppAppearancePreference.storageKey) private var appearanceChoice: AppAppearancePreference = .defaultValue
    @AppStorage(AppSettings.animationsEnabledKey) private var animationsEnabled: Bool = true
    @AppStorage(AppSettings.defaultHighlightColorKey) private var defaultHighlightColorRaw: String = AnnotationColor.amber.rawValue
    @AppStorage(AppSettings.readAlongModeKey) private var readAlongModeRaw: String = AppSettings.initialReadAlongModeRaw()
    @AppStorage(AppSettings.backgroundAudioKey) private var backgroundAudioEnabled: Bool = false
    @AppStorage(AppSettings.alignmentChoiceKey) private var alignmentChoice: AlignmentChoice = .normal
    @State private var path: [SettingsFolder] = []
    @State private var wideSelection: SettingsFolder? = .appearance
    @State private var showHelp = false
    @State private var showWelcome = false
    @State private var showSourceGuide = false
    @State private var showTipJar = false
    @State private var showLicences = false
    @State private var modelDownload: (id: UUID, variant: String, progress: Double)?
    @State private var modelDownloadError: (variant: String, message: String)?
    @State private var backupModel = LibraryBackupModel()
    @Environment(\.modelContext) private var modelContext
    @Environment(AlignmentCoordinator.self) private var alignmentCoordinator: AlignmentCoordinator?
    @Environment(AudioCoordinator.self) private var audioCoordinator: AudioCoordinator?

    private var backupService: LibraryBackupService {
        LibraryBackupService(modelContext: modelContext, alignment: alignmentCoordinator, audio: audioCoordinator)
    }

    private var readAlongMode: Binding<ReadAlongMode> {
        Binding(
            get: { ReadAlongMode(rawValue: readAlongModeRaw) ?? .off },
            set: { readAlongModeRaw = $0.rawValue }
        )
    }

    private var highlightColor: Binding<AnnotationColor> {
        Binding(
            get: { AnnotationColor(rawValue: defaultHighlightColorRaw) ?? .amber },
            set: { defaultHighlightColorRaw = $0.rawValue }
        )
    }

    private var version: String {
        let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        return "v\(number)"
    }

    var body: some View {
        GeometryReader { geometry in
            let showsSplit = horizontalSizeClass == .regular
                && geometry.size.width >= 700
            ZStack {
                if showsSplit {
                    splitNavigation
                } else {
                    stackNavigation
                }
            }
            .onChange(of: showsSplit) { _, isWide in
                if isWide {
                    wideSelection = path.last ?? .appearance
                } else {
                    path = [wideSelection ?? .appearance]
                }
            }
        }
        .sheet(isPresented: $showSourceGuide) {
            SourceGuideView()
        }
        .sheet(isPresented: $showHelp) {
            EcholeafHelpView()
        }
        .fullScreenCover(isPresented: $showWelcome) {
            OnboardingView(mode: .replay(onDone: { showWelcome = false }))
        }
        .sheet(isPresented: $showTipJar) {
            TipJarSheet(tipJar: tipJar)
        }
        .sheet(isPresented: $showLicences) {
            FontLicencesView()
        }
        .appPresentationSurface(appTheme)
        .onAppear {
            tipJar.loadProductsIfNeeded()
            backupModel.refresh(backupService)
        }
    }

    private var splitNavigation: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $wideSelection) {
                folderLinks(selected: wideSelection ?? .appearance)
            }
            .accessibilityIdentifier("settings.root")
            .appListSurface(appTheme)
            .appNavigationBar(appTheme)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 245, ideal: 268, max: 300)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            let folder = wideSelection ?? .appearance
            folderPage(folder)
                .id(folder)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var stackNavigation: some View {
        NavigationStack(path: $path) {
            List {
                folderLinks()
            }
            .accessibilityIdentifier("settings.root")
            .listStyle(.insetGrouped)
            .appListSurface(appTheme)
            .appNavigationBar(appTheme)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            #if !targetEnvironment(macCatalyst)
            .toolbar { doneToolbar }
            #endif
            .navigationDestination(for: SettingsFolder.self) { folder in
                folderPage(folder)
            }
        }
    }

    private func folderLinks(selected: SettingsFolder? = nil) -> some View {
        ForEach(SettingsFolder.allCases, id: \.self) { folder in
            let values = summary(for: folder)
            let selectedInk = selected == folder ? appTheme.readerPalette?.onAccent : nil
            NavigationLink(value: folder) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: folder.icon)
                        .font(.body)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: 24)
                        .foregroundStyle(selectedInk ?? appTheme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(folder.title)
                            .foregroundStyle(selectedInk.map { AnyShapeStyle($0) } ?? appTheme.primary)
                        if !values.isEmpty {
                            Text(values.joined(separator: " · "))
                                .font(.subheadline)
                                .foregroundStyle(selectedInk.map { AnyShapeStyle($0) } ?? appTheme.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            .appListRows(appTheme, selected: selected == folder)
            .accessibilityLabel(folder.title)
            .accessibilityValue(values.joined(separator: ", "))
            .accessibilityIdentifier("settings.folder.\(folder.rawValue)")
        }
    }

    private func summary(for folder: SettingsFolder) -> [String] {
        switch folder {
        case .appearance: [appearanceChoice.label]
        case .reading: [highlightColor.wrappedValue.rawValue.capitalized]
        case .audio: [readAlongMode.wrappedValue.label, alignmentChoice.title]
        case .backup: [ICloudSync.shared.isEnabled ? "iCloud Drive on" :
            backupModel.lastBackup.map { "Last backup \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Not backed up yet"]
        case .support: []
        case .about: [version]
        }
    }

    private func folderPage(_ folder: SettingsFolder) -> some View {
        Form {
            switch folder {
            case .appearance: appearance
            case .reading:
                reading
                #if os(iOS) && !targetEnvironment(macCatalyst)
                if #available(iOS 27.1, *) { DuoCoverSettings() }
                #endif
            case .audio: readAlongAndAudio
            case .backup:
                ICloudSyncSection()
                LibraryBackupSections(model: backupModel, service: backupService)
            case .support: support
            case .about: about
            }
        }
        .formStyle(.grouped)
        .libraryBackupFlow(backupModel, service: backupService, enabled: folder == .backup)
        .accessibilityIdentifier("settings.page.\(folder.rawValue)")
        .appListSurface(appTheme)
        .appNavigationBar(appTheme)
        .tint(appTheme.accent)
        .navigationTitle(folder.title)
        .navigationBarTitleDisplayMode(.inline)
        #if !targetEnvironment(macCatalyst)
        .toolbar { doneToolbar }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    @ToolbarContentBuilder
    private var doneToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
    #endif

    private var appearance: some View {
        Section {
            Picker("App Theme", selection: $appearanceChoice) {
                ForEach(AppAppearancePreference.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.theme")

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Page-turn animations", isOn: $animationsEnabled)
                    .accessibilityIdentifier("settings.animations")
                settingNote(animationsEnabled ? "Animates page changes." : "Changes pages instantly.")
            }
        } footer: {
            Text("Page colors and fonts are in Aa in the reader.")
                .foregroundStyle(appTheme.secondary)
        }
        .appListRows(appTheme)
    }

    private var reading: some View {
        Section {
            Picker(selection: highlightColor) {
                ForEach(AnnotationColor.allCases, id: \.self) { color in
                    Text(color.rawValue.capitalized).tag(color)
                }
            } label: {
                Label {
                    Text("Default highlight color")
                } icon: {
                    Circle()
                        .fill(highlightColor.wrappedValue.swatch)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.highlightColor")
        } footer: {
            Text("Select words in the reader, then choose Highlight Selection.")
                .foregroundStyle(appTheme.secondary)
        }
        .appListRows(appTheme)
    }

    private var readAlongAndAudio: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Picker("Follow the narration", selection: readAlongMode) {
                    ForEach([ReadAlongMode.word, .sentence, .off]) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.readAlong")
                settingNote(readAlongNote)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("Alignment", selection: $alignmentChoice) {
                    ForEach(AlignmentChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.alignment")
                settingNote(alignmentChoice.note)
            }

            modelPrefetchRow
            if let error = modelDownloadError, error.variant == alignmentChoice.modelIdentifier {
                Text(error.message)
                    .font(.caption)
                    .foregroundStyle(appTheme.warning)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Keep playing across books", isOn: $backgroundAudioEnabled)
                    .accessibilityIdentifier("settings.backgroundAudio")
                settingNote(backgroundAudioEnabled
                    ? "Opening another book leaves the current audiobook playing."
                    : "Opening another audiobook switches playback to it.")
            }
        }
        .appListRows(appTheme)
    }

    private var readAlongNote: String {
        switch readAlongMode.wrappedValue {
        case .word: "Tints each spoken word in an aligned audiobook."
        case .sentence: "Underlines the current sentence in an aligned audiobook."
        case .off: "Leaves text unmarked during narration."
        }
    }

    private func settingNote(_ note: String) -> some View {
        Text(note)
            .font(.caption)
            .foregroundStyle(appTheme.secondary)
    }

    private var support: some View {
        Section {
            Button {
                showHelp = true
            } label: {
                Label(EcholeafHelpContent.title, systemImage: "questionmark.circle")
            }
            Button {
                showWelcome = true
            } label: {
                Label("Show Welcome Again", systemImage: "arrow.counterclockwise")
            }
            Button {
                showSourceGuide = true
            } label: {
                Label("Where to find books & audiobooks", systemImage: "books.vertical")
            }
            if !tipJar.products.isEmpty {
                Button {
                    showTipJar = true
                } label: {
                    Label("Leave a tip", systemImage: "heart")
                }
            }
            Link(destination: SupportLinks.report) {
                Label("Report a problem", systemImage: "ladybug")
            }
            Link(destination: SupportLinks.email) {
                Label("Email the developer", systemImage: "envelope")
            }
            Link(destination: SupportLinks.privacy) {
                Label("Privacy Policy", systemImage: "hand.raised")
            }
        }
        .appListRows(appTheme)
        .tint(appTheme.accent)
    }

    private var about: some View {
        Section {
            LabeledContent("Version", value: version)
            Button("Licences") { showLicences = true }
                .tint(appTheme.accent)
        }
        .appListRows(appTheme)
    }

    /// One row, three states: downloaded / downloading (live progress) /
    /// prefetch button. Same `WhisperAligner` download the aligner itself
    /// runs, so a prefetched model is exactly what the first job finds.
    @ViewBuilder
    private var modelPrefetchRow: some View {
        let variant = alignmentChoice.modelIdentifier
        if let download = modelDownload, download.variant == variant {
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading alignment model…")
                ProgressView(value: download.progress)
                    .tint(appTheme.accent)
            }
        } else if WhisperAligner.isModelDownloaded(variant: variant) {
            Label("Alignment model downloaded", systemImage: "checkmark.circle")
                .foregroundStyle(appTheme.secondary)
        } else {
            Button {
                downloadModel(variant: variant)
            } label: {
                Label("Download alignment model (\(alignmentChoice.modelDownloadSize))", systemImage: "arrow.down.circle")
            }
            .disabled(modelDownload != nil)
            .tint(appTheme.accent)
        }
    }

    private func downloadModel(variant: String) {
        let id = UUID()
        modelDownloadError = nil
        modelDownload = (id, variant, 0)
        Task {
            defer { modelDownload = nil }
            do {
                try await WhisperAligner.prefetchModel(variant: variant) { fraction in
                    Task { @MainActor in
                        guard let download = modelDownload, download.id == id else { return }
                        modelDownload?.progress = max(download.progress, fraction)
                    }
                }
            } catch {
                modelDownloadError = (variant, error.localizedDescription)
            }
        }
    }

}

private struct FontLicencesView: View {
    @Environment(\.appTheme) private var appTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Reading fonts") {
                    ForEach(ReaderFont.allCases) { font in
                        if let folder = font.licenceFolder {
                            NavigationLink(font.title) {
                                licence(font.title, folder: folder)
                            }
                            .appListRows(appTheme)
                        }
                    }
                }
            }
            .appListSurface(appTheme)
            .appNavigationBar(appTheme)
            .navigationTitle("Licences")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .appPresentationSurface(appTheme)
        .tint(appTheme.readerPalette?.accent)
        .frame(idealWidth: 540, idealHeight: 520)
    }

    private func licence(_ title: String, folder: String) -> some View {
        let url = Bundle.main.url(forResource: "OFL", withExtension: "txt", subdirectory: "Licences/\(folder)")
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return ScrollView {
            Text(text ?? "Licence unavailable.")
                .textSelection(.enabled)
                .frame(maxWidth: 650, alignment: .leading)
                .padding()
        }
        .appListSurface(appTheme)
        .appNavigationBar(appTheme)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TipJarSheet: View {
    @Environment(\.appTheme) private var appTheme
    let tipJar: TipJar
    @Environment(\.dismiss) private var dismiss
    @State private var feedback: TipJar.PurchaseFeedback?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(tipJar.products) { product in
                        TipGroup(product: product) { quantity in
                            Task {
                                guard !tipJar.isPurchasing else { return }
                                feedback = nil
                                feedback = await tipJar.purchase(product, quantity: quantity)
                            }
                        }
                        .disabled(tipJar.isPurchasing)
                        .appListRows(appTheme)
                    }
                } header: {
                    Text("Thanks for helping keep Echoleaf free.")
                        .textCase(nil)
                        .foregroundStyle(appTheme.secondary)
                } footer: {
                    Group {
                        switch feedback {
                        case .thankYou:
                            Text("Thank you for your tip!")
                        case .pending:
                            Text("Your tip is pending and will complete once approved.")
                        case .failed:
                            Text("We couldn’t confirm your tip.")
                        case nil:
                            EmptyView()
                        }
                    }
                    .foregroundStyle(appTheme.secondary)
                }
            }
            .formStyle(.grouped)
            .appListSurface(appTheme)
            .appNavigationBar(appTheme)
            .navigationTitle("Leave a tip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .appPresentationSurface(appTheme)
        .tint(appTheme.accent)
        .presentationDetents([.medium, .large])
    }
}

private struct TipGroup: View {
    let product: Product
    let buy: (Int) -> Void
    @State private var quantity = TipJar.quantities.lowerBound

    var body: some View {
        DisclosureGroup {
            Stepper("Quantity \(quantity)", value: $quantity, in: TipJar.quantities)
            Button("Tip \(formattedTotal(for: quantity))") { buy(quantity) }
        } label: {
            LabeledContent {
                Text("\(product.displayPrice) to \(formattedTotal(for: TipJar.quantities.upperBound))")
            } label: {
                Text(product.displayName)
            }
        }
    }

    private func formattedTotal(for quantity: Int) -> String {
        (product.price * Decimal(quantity)).formatted(product.priceFormatStyle)
    }
}

struct SettingsPresentation: ViewModifier {
    @Binding var isPresented: Bool
    #if targetEnvironment(macCatalyst)
    @Environment(TipJar.self) private var tipJar
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content.sheet(isPresented: $isPresented) {
            if #available(macCatalyst 18, *) {
                MacSettingsSheet(tipJar: tipJar)
                    .presentationSizing(.fitted)
            } else {
                MacSettingsSheet(tipJar: tipJar)
            }
        }
        #else
        if #available(iOS 18, *) {
            content.sheet(isPresented: $isPresented) {
                SettingsView()
                    .presentationSizing(.page)
            }
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            // iPadOS 17 lacks presentation sizing, and its sheet can be
            // narrower than both columns even in a wide window.
            content.fullScreenCover(isPresented: $isPresented) {
                SettingsView()
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                SettingsView()
            }
        }
        #endif
    }
}

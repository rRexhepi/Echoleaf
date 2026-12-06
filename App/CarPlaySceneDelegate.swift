#if os(iOS) && !targetEnvironment(macCatalyst)
import CarPlay
import InkAndEchoCore
import Observation
import OSLog
import SwiftData
import UIKit

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate,
    CPTabBarTemplateDelegate, CPNowPlayingTemplateObserver {
    private let audio = InkAndEchoApp.audio
    private let context = InkAndEchoApp.container.mainContext
    private let recent = CPListTemplate(title: "Continue Listening", sections: [])
    private let library = CPListTemplate(title: "Library", sections: [])
    private let chapterTab = CPListTemplate(title: "Chapters", sections: [])
    private var interface: CPInterfaceController?
    private var chapterSource: CarPlayChapters?
    private var chapterTask: Task<Void, Never>?
    private var chapters: [AudiobookChapters.Chapter] = []
    private weak var nowPlayingChapters: CPListTemplate?
    private var connectionID = UUID()
    nonisolated private static let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "CarPlay")

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        interface = interfaceController
        audio.isCarPlayConnected = true
        recent.tabImage = UIImage(systemName: "clock")
        recent.emptyViewTitleVariants = ["No recent audiobooks"]
        recent.emptyViewSubtitleVariants = ["Choose an audiobook in Library."]
        library.tabImage = UIImage(systemName: "books.vertical")
        library.emptyViewTitleVariants = ["No audiobooks"]
        library.emptyViewSubtitleVariants = ["Attach an audiobook in Echoleaf on your iPhone."]
        chapterTab.tabImage = UIImage(systemName: "list.bullet")

        let tabs = CPTabBarTemplate(templates: [recent, library, chapterTab])
        tabs.delegate = self
        CPNowPlayingTemplate.shared.add(self)
        refreshBooks()
        refreshChapters(force: true)
        configureNowPlaying()
        observePlayback(connectionID)
        interfaceController.setRootTemplate(tabs, animated: false) { [weak self] success, error in
            Self.logTemplateFailure(success, error)
            if success, self?.audio.engine.state == .playing { self?.showNowPlaying() }
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        guard interface === controller else { return }
        connectionID = UUID()
        chapterTask?.cancel()
        chapterTask = nil
        chapterSource = nil
        chapters = []
        nowPlayingChapters = nil
        interface = nil
        audio.isCarPlayConnected = false
        CPNowPlayingTemplate.shared.remove(self)
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        if selectedTemplate === chapterTab {
            refreshChapters()
        } else {
            refreshBooks()
        }
    }

    private func observePlayback(_ connection: UUID) {
        withObservationTracking {
            _ = audio.loadedBookID
            _ = audio.engine.state
            _ = audio.sleepTarget
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connectionID == connection, self.interface != nil else { return }
                self.observePlayback(connection)
                self.refreshBooks()
                self.refreshChapters()
                self.configureNowPlaying()
            }
        }
    }

    private func refreshBooks() {
        do {
            let books = try context.fetch(FetchDescriptor<Book>()).filter { $0.audiobookFileURL != nil }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            let listenedTo = books.compactMap { book in book.progress.map { (book, $0.lastReadAt) } }
                .sorted { $0.1 > $1.1 }.map(\.0)
            library.emptyViewTitleVariants = ["No audiobooks"]
            library.emptyViewSubtitleVariants = ["Attach an audiobook in Echoleaf on your iPhone."]
            updateList(library, values: books) { [weak self] in self?.bookRow($0) }
            updateList(recent, values: listenedTo) { [weak self] in self?.bookRow($0) }
        } catch {
            Self.logger.error("Could not read the CarPlay library: \(error.localizedDescription)")
            library.emptyViewTitleVariants = ["Library unavailable"]
            library.emptyViewSubtitleVariants = []
            library.updateSections([])
            recent.updateSections([])
        }
    }

    private func bookRow(_ book: Book) -> CPListItem {
        let id = book.id
        let cover = book.coverImageData.flatMap { UIImage(data: $0) }
        let detail = book.resolvedAudiobookURL == nil ? "Audiobook file missing" : book.author
        let item = CPListItem(text: book.title, detailText: detail, image: cover)
        item.isPlaying = audio.loadedBookID == id && audio.engine.state == .playing
        item.handler = { [weak self] _, complete in
            defer { complete() }
            self?.play(bookID: id)
        }
        return item
    }

    private func book(withID id: UUID) -> Book? {
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate<Book> { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func play(bookID: UUID, chapterStart: TimeInterval? = nil) {
        guard let book = book(withID: bookID), book.resolvedAudiobookURL != nil else {
            showPlaybackError("Audiobook file missing")
            refreshBooks()
            return
        }
        do {
            guard try audio.playFromCarPlay(book: book, chapterStart: chapterStart) else {
                showPlaybackError("Couldn’t open audiobook")
                return
            }
            refreshChapters()
            showNowPlaying()
        } catch {
            Self.logger.error("Could not start CarPlay playback: \(error.localizedDescription)")
            showPlaybackError("Couldn’t start playback")
        }
    }

    private func refreshChapters(force: Bool = false) {
        let source: CarPlayChapters? = audio.loadedBookID.flatMap { id in
            guard let book = book(withID: id), let url = book.resolvedAudiobookURL else { return nil }
            return CarPlayChapters(bookID: id, audioURL: url, ebookURL: book.resolvedEbookURL,
                                   alignmentURL: book.resolvedAlignmentMapURL, duration: audio.engine.duration)
        }
        guard force || source != chapterSource else { return }
        chapterTask?.cancel()
        chapterTask = nil
        chapterSource = source
        chapters = []
        updateChapterList(chapterTab)
        if let nowPlayingChapters { updateChapterList(nowPlayingChapters) }
        guard let source else { return }
        chapterTab.emptyViewTitleVariants = ["Loading chapters…"]
        chapterTask = Task { [weak self] in
            let chapters = await source.load()
            guard let self, !Task.isCancelled else { return }
            self.chapterTask = nil
            self.chapters = chapters
            self.updateChapterList(self.chapterTab)
            if let list = self.nowPlayingChapters { self.updateChapterList(list) }
            self.configureNowPlaying()
        }
    }

    private func updateChapterList(_ list: CPListTemplate) {
        list.emptyViewTitleVariants = [audio.hasAudio ? "No chapters available" : "Choose an audiobook first"]
        guard let id = chapterSource?.bookID else {
            list.updateSections([])
            return
        }
        updateList(list, values: chapters) { [weak self] chapter in
            let elapsed = Duration.seconds(chapter.startSeconds)
            let pattern: Duration.TimeFormatStyle.Pattern = chapter.startSeconds >= 3600 ? .hourMinuteSecond : .minuteSecond
            let row = CPListItem(text: chapter.title, detailText: elapsed.formatted(.time(pattern: pattern)))
            row.handler = { [weak self] _, complete in
                defer { complete() }
                guard self?.audio.loadedBookID == id else { return }
                self?.play(bookID: id, chapterStart: chapter.startSeconds)
            }
            return row
        }
    }

    private func configureNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = !chapters.isEmpty
        template.upNextTitle = "Chapters"
        guard audio.hasAudio else {
            template.updateNowPlayingButtons([])
            return
        }
        let speed = CPNowPlayingPlaybackRateButton { [weak self] _ in
            guard let self else { return }
            let rates = AudioCoordinator.playbackRates
            self.audio.setPlaybackRate(rates.first { $0 > self.audio.engine.rate } ?? rates[0])
        }
        var buttons: [CPNowPlayingButton] = [speed]
        if !chapters.isEmpty {
            buttons.append(imageButton("backward.end.fill", label: "Previous chapter") { [weak self] in self?.skipChapter(forward: false) })
            buttons.append(imageButton("forward.end.fill", label: "Next chapter") { [weak self] in self?.skipChapter(forward: true) })
        }
        let sleep = imageButton("moon.zzz", label: "Sleep timer") { [weak self] in self?.showSleepTimer() }
        sleep.isSelected = audio.sleepTarget != nil
        buttons.append(sleep)
        template.updateNowPlayingButtons(buttons)
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor [weak self] in self?.showNowPlayingChapters() }
    }

    private func showNowPlayingChapters() {
        let list = CPListTemplate(title: "Chapters", sections: [])
        nowPlayingChapters = list
        updateChapterList(list)
        interface?.pushTemplate(list, animated: true, completion: Self.logTemplateFailure)
    }

    private func skipChapter(forward: Bool) {
        guard chapterSource?.bookID == audio.loadedBookID else { return }
        let position = audio.engine.currentTime
        let chapter = forward ? chapters.first { $0.startSeconds > position + 0.05 }
            : chapters.last { $0.startSeconds <= position - 3 } ?? chapters.first
        guard let chapter else { return }
        audio.disarmShadowing()
        audio.engine.seek(to: chapter.startSeconds)
    }

    private var chapterEnd: TimeInterval? {
        let position = audio.engine.currentTime
        guard chapterSource?.bookID == audio.loadedBookID, !chapters.isEmpty else { return nil }
        return chapters.dropFirst().first { $0.startSeconds > position }?.startSeconds ?? audio.engine.duration
    }

    private func showSleepTimer() {
        func option(_ title: String, action: @escaping (AudioCoordinator) -> Void) -> CPListItem {
            let item = CPListItem(text: title, detailText: nil)
            item.handler = { [weak self] _, complete in
                defer { complete() }
                guard let self else { return }
                action(self.audio)
                self.showNowPlaying()
            }
            return item
        }
        var options = [option("Off") { $0.cancelSleepTimer() }]
        options += AudioCoordinator.sleepMinutes.map { minutes in
            option("\(minutes) min") { $0.setSleepTimer(minutes: minutes) }
        }
        if let end = chapterEnd, end > audio.engine.currentTime + 1 {
            options.append(option("End of chapter") { [weak self] audio in
                guard let end = self?.chapterEnd, end > audio.engine.currentTime + 1 else { return }
                audio.setSleepTimer(untilAudioTime: end)
            })
        }
        let template = CPListTemplate(title: "Sleep Timer", sections: [CPListSection(items: options)])
        interface?.pushTemplate(template, animated: true, completion: Self.logTemplateFailure)
    }

    private func imageButton(_ symbol: String, label: String, action: @escaping () -> Void) -> CPNowPlayingImageButton {
        let image = UIImage(systemName: symbol) ?? UIImage()
        image.accessibilityLabel = label
        return CPNowPlayingImageButton(image: image) { _ in action() }
    }

    private func showNowPlaying() {
        guard let interface else { return }
        let template = CPNowPlayingTemplate.shared
        if interface.topTemplate === template { return }
        if interface.templates.contains(where: { $0 === template }) {
            interface.pop(to: template, animated: true, completion: Self.logTemplateFailure)
        } else {
            interface.pushTemplate(template, animated: true, completion: Self.logTemplateFailure)
        }
    }

    private func showPlaybackError(_ title: String) {
        let okay = CPAlertAction(title: "OK", style: .default) { _ in }
        let alert = CPAlertTemplate(titleVariants: [title], actions: [okay])
        interface?.presentTemplate(alert, animated: true, completion: Self.logTemplateFailure)
    }

    // CarPlay caps the rows in each template. Page in place to keep every
    // item reachable within the system's navigation stack limit.
    private func updateList<Value>(
        _ list: CPListTemplate, values: [Value], page: Int = 0, makeRow: @escaping (Value) -> CPListItem?
    ) {
        let limit = CPListTemplate.maximumItemCount
        guard values.count > limit, limit > 2 else {
            list.updateSections(values.isEmpty ? [] : [CPListSection(items: values.prefix(limit).compactMap(makeRow))])
            return
        }
        let size = limit - 2
        var rows = values.dropFirst(page * size).prefix(size).compactMap(makeRow)
        func pageRow(_ title: String, _ next: Int) -> CPListItem {
            let item = CPListItem(text: title, detailText: nil)
            item.handler = { [weak self, weak list] _, complete in
                defer { complete() }
                guard let list else { return }
                self?.updateList(list, values: values, page: next, makeRow: makeRow)
            }
            return item
        }
        if page > 0 { rows.insert(pageRow("Previous", page - 1), at: 0) }
        if (page + 1) * size < values.count { rows.append(pageRow("More", page + 1)) }
        list.updateSections([CPListSection(items: rows)])
    }

    private nonisolated static func logTemplateFailure(_ success: Bool, _ error: (any Error)?) {
        if !success, let error { logger.error("CarPlay template: \(error.localizedDescription)") }
    }
}
#endif

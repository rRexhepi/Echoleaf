#if os(iOS) && !targetEnvironment(macCatalyst)
import CarPlay
import ImageIO
import InkAndEchoCore
import Observation
import OSLog
import SwiftData
import UIKit

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate,
    CPTabBarTemplateDelegate, CPNowPlayingTemplateObserver {
    private struct BookRow: Equatable {
        let id: UUID
        let title: String
        let detail: String
    }

    private let audio = InkAndEchoApp.audio
    private let context = InkAndEchoApp.container.mainContext
    private let recent = CPListTemplate(title: "Continue Listening", sections: [])
    private let library = CPListTemplate(title: "Library", sections: [])
    private let chapterTab = CPListTemplate(title: "Chapters", sections: [])
    private let covers = NSCache<NSUUID, UIImage>()
    private var books: [UUID: Book] = [:]
    private var libraryRows: [BookRow] = []
    private var recentRows: [BookRow] = []
    private var bookPages: [CPListTemplate: Int] = [:]
    private var interface: CPInterfaceController?
    private var observedAudioFileRevision = 0
    private var observedPlayingBookID: UUID?
    private var displayedPlaybackRate: Float?
    private var sleepButton: CPNowPlayingImageButton?
    private var chapterSource: CarPlayChapters?
    private var chapterTask: Task<Void, Never>?
    private var chapters: [AudiobookChapters.Chapter] = []
    private weak var nowPlayingChapters: CPListTemplate?
    private var connectionID = UUID()
    nonisolated private static let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "CarPlay")

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        let connection = UUID()
        connectionID = connection
        interface = interfaceController
        audio.isCarPlayConnected = true
        observedAudioFileRevision = audio.audioFileRevision
        observedPlayingBookID = playingBookID
        covers.countLimit = CPListTemplate.maximumItemCount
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
        refreshBooks(force: true)
        refreshChapters(force: true)
        configureNowPlaying()
        observePlayback(connection)
        interfaceController.setRootTemplate(tabs, animated: false) { @Sendable [weak self] success, error in
            Self.logTemplateFailure(success, error)
            guard success else { return }
            Task { @MainActor [weak self] in
                guard let self, self.connectionID == connection, self.audio.engine.state == .playing else { return }
                self.showNowPlaying()
            }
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
        sleepButton = nil
        covers.removeAllObjects()
        books = [:]
        bookPages = [:]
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
            _ = audio.audioFileRevision
            _ = audio.engine.state
            _ = audio.engine.rate
            _ = audio.sleepTarget
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connectionID == connection, self.interface != nil else { return }
                self.observePlayback(connection)
                if self.observedAudioFileRevision != self.audio.audioFileRevision {
                    self.observedAudioFileRevision = self.audio.audioFileRevision
                    self.refreshChapters()
                    self.configureNowPlaying()
                } else if self.audio.hasAudio, self.displayedPlaybackRate != self.audio.engine.rate {
                    self.configureNowPlaying()
                }
                let playingID = self.playingBookID
                if self.observedPlayingBookID != playingID {
                    self.observedPlayingBookID = playingID
                    self.refreshRecent()
                    self.updatePlayingIndicators()
                }
                let hasSleepTimer = self.audio.sleepTarget != nil
                if let button = self.sleepButton, button.isSelected != hasSleepTimer {
                    button.isSelected = hasSleepTimer
                    let template = CPNowPlayingTemplate.shared
                    template.updateNowPlayingButtons(template.nowPlayingButtons)
                }
            }
        }
    }

    private var playingBookID: UUID? {
        audio.engine.state == .playing ? audio.loadedBookID : nil
    }

    private func refreshBooks(force: Bool = false) {
        do {
            let attached = try context.fetch(FetchDescriptor<Book>()).filter { $0.audiobookFileURL != nil }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            books = Dictionary(uniqueKeysWithValues: attached.map { ($0.id, $0) })
            let rows = attached.map { book in
                BookRow(id: book.id, title: book.title,
                        detail: book.resolvedAudiobookURL == nil ? "Audiobook file missing" : book.author)
            }
            library.emptyViewTitleVariants = ["No audiobooks"]
            library.emptyViewSubtitleVariants = ["Attach an audiobook in Echoleaf on your iPhone."]
            if force || rows != libraryRows {
                libraryRows = rows
                updateList(library, values: rows) { [weak self] in self?.bookItem($0) }
            }
            refreshRecent(force: force)
        } catch {
            Self.logger.error("Could not read the CarPlay library: \(error.localizedDescription)")
            books = [:]
            libraryRows = []
            recentRows = []
            library.emptyViewTitleVariants = ["Library unavailable"]
            library.emptyViewSubtitleVariants = []
            library.updateSections([])
            recent.updateSections([])
        }
    }

    private func refreshRecent(force: Bool = false) {
        let descriptor = FetchDescriptor<ReadingProgress>(
            predicate: #Predicate { $0.currentAudioSeconds > 0 },
            sortBy: [SortDescriptor(\.lastReadAt, order: .reverse)]
        )
        let rowsByID = Dictionary(uniqueKeysWithValues: libraryRows.map { ($0.id, $0) })
        var rows = playingBookID.flatMap { rowsByID[$0] }.map { [$0] } ?? []
        var included = Set(rows.map(\.id))
        do {
            for progress in try context.fetch(descriptor) {
                guard let id = progress.book?.id, let row = rowsByID[id], included.insert(id).inserted else { continue }
                rows.append(row)
            }
        } catch {
            Self.logger.error("Could not read recent audiobook positions: \(error.localizedDescription)")
        }
        if force || rows != recentRows {
            recentRows = rows
            updateList(recent, values: rows) { [weak self] in self?.bookItem($0) }
        }
    }

    private func updatePlayingIndicators() {
        let playing = playingBookID
        for section in library.sections + recent.sections {
            for case let item as CPListItem in section.items {
                guard let id = item.userInfo as? UUID else { continue }
                if item.isPlaying != (id == playing) { item.isPlaying = id == playing }
            }
        }
    }

    private func bookItem(_ row: BookRow) -> CPListItem {
        let id = row.id
        let item = CPListItem(text: row.title, detailText: row.detail, image: cover(for: id))
        item.userInfo = id
        item.isPlaying = id == playingBookID
        item.handler = { [weak self] _, complete in
            defer { complete() }
            self?.play(bookID: id)
        }
        return item
    }

    private func cover(for id: UUID) -> UIImage? {
        let key = id as NSUUID
        if let cached = covers.object(forKey: key) { return cached }
        let size = CPListItem.maximumImageSize
        let scale = max(1, interface?.carTraitCollection.displayScale ?? 1)
        guard let data = books[id]?.coverImageData,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(size.width, size.height) * scale,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail, scale: scale, orientation: .up)
        covers.setObject(image, forKey: key)
        return image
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
            return CarPlayChapters(bookID: id, audioFileRevision: audio.audioFileRevision,
                                   audioURL: url, ebookURL: book.resolvedEbookURL,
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
        guard let source = chapterSource else {
            list.updateSections([])
            return
        }
        updateList(list, values: chapters) { [weak self] chapter in
            let elapsed = Duration.seconds(chapter.startSeconds)
            let pattern: Duration.TimeFormatStyle.Pattern = chapter.startSeconds >= 3600 ? .hourMinuteSecond : .minuteSecond
            let row = CPListItem(text: chapter.title, detailText: elapsed.formatted(.time(pattern: pattern)))
            row.handler = { [weak self] _, complete in
                defer { complete() }
                guard self?.audio.audioFileRevision == source.audioFileRevision else { return }
                self?.play(bookID: source.bookID, chapterStart: chapter.startSeconds)
            }
            return row
        }
    }

    private func configureNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = !chapters.isEmpty
        template.upNextTitle = "Chapters"
        guard audio.hasAudio else {
            displayedPlaybackRate = nil
            sleepButton = nil
            template.updateNowPlayingButtons([])
            return
        }
        let rate = audio.engine.rate
        displayedPlaybackRate = rate
        var buttons: [CPNowPlayingButton] = [playbackRateButton(rate: rate)]
        if !chapters.isEmpty {
            buttons.append(imageButton("backward.end.fill", label: "Previous chapter") { [weak self] in self?.skipChapter(forward: false) })
            buttons.append(imageButton("forward.end.fill", label: "Next chapter") { [weak self] in self?.skipChapter(forward: true) })
        }
        let sleep = imageButton("moon.zzz", label: "Sleep timer") { [weak self] in self?.showSleepTimer() }
        sleep.isSelected = audio.sleepTarget != nil
        sleepButton = sleep
        buttons.append(sleep)
        template.updateNowPlayingButtons(buttons)
    }

    private func playbackRateButton(rate: Float) -> CPNowPlayingImageButton {
        // The system rate button displays 0× when the playback clock is
        // paused. This button shows the rate the audiobook will resume at.
        let multiplier = rate.formatted(.number.precision(.fractionLength(0...2)))
        let label = "\(multiplier)×" as NSString
        let size = CPNowPlayingButtonMaximumImageSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, interface?.carTraitCollection.displayScale ?? 1)
        let font = UIFont.systemFont(ofSize: 12, weight: .semibold, width: .condensed)
        let labelWidth = label.size(withAttributes: [.font: font]).width
        let fittedFont = font.withSize(font.pointSize * min(1, (size.width - 1) / labelWidth))
        let attributes: [NSAttributedString.Key: Any] = [.font: fittedFont, .foregroundColor: UIColor.black]
        let labelSize = label.size(withAttributes: attributes)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            label.draw(at: CGPoint(x: (size.width - labelSize.width) / 2, y: (size.height - labelSize.height) / 2),
                       withAttributes: attributes)
        }.withRenderingMode(.alwaysTemplate)
        return imageButton(image, label: "Playback speed \(label)") { [weak self] in
            guard let self else { return }
            let rates = AudioCoordinator.playbackRates
            self.audio.setPlaybackRate(rates.first { $0 > self.audio.engine.rate } ?? rates[0])
        }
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
        guard chapterSource?.audioFileRevision == audio.audioFileRevision else { return }
        let position = audio.engine.currentTime
        let chapter = forward ? chapters.first { $0.startSeconds > position + 0.05 }
            : chapters.last { $0.startSeconds <= position - 3 } ?? chapters.first
        guard let chapter else { return }
        audio.disarmShadowing()
        audio.engine.seek(to: chapter.startSeconds)
    }

    private var chapterEnd: TimeInterval? {
        let position = audio.engine.currentTime
        guard chapterSource?.audioFileRevision == audio.audioFileRevision, !chapters.isEmpty else { return nil }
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

    private func imageButton(
        _ symbol: String, label: String, action: @escaping @MainActor @Sendable () -> Void
    ) -> CPNowPlayingImageButton {
        imageButton(UIImage(systemName: symbol) ?? UIImage(), label: label, action: action)
    }

    private func imageButton(
        _ image: UIImage, label: String, action: @escaping @MainActor @Sendable () -> Void
    ) -> CPNowPlayingImageButton {
        image.accessibilityLabel = label
        return CPNowPlayingImageButton(image: image) { @Sendable _ in
            Task { @MainActor in action() }
        }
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
        guard let interface, interface.presentedTemplate == nil else { return }
        let okay = CPAlertAction(title: "OK", style: .default) { @Sendable _ in }
        let alert = CPAlertTemplate(titleVariants: [title], actions: [okay])
        interface.presentTemplate(alert, animated: true, completion: Self.logTemplateFailure)
    }

    // CarPlay caps the rows in each template. Page in place to keep every
    // item reachable within the system's navigation stack limit.
    private func updateList<Value>(
        _ list: CPListTemplate, values: [Value], requestedPage: Int? = nil, makeRow: @escaping (Value) -> CPListItem?
    ) {
        let limit = CPListTemplate.maximumItemCount
        let keepsPage = list === library || list === recent
        guard values.count > limit, limit > 2 else {
            if keepsPage { bookPages[list] = 0 }
            list.updateSections(values.isEmpty ? [] : [CPListSection(items: values.prefix(limit).compactMap(makeRow))])
            return
        }
        let size = limit - 2
        let page = min(requestedPage ?? bookPages[list] ?? 0, (values.count - 1) / size)
        if keepsPage { bookPages[list] = page }
        var rows = values.dropFirst(page * size).prefix(size).compactMap(makeRow)
        func pageRow(_ title: String, _ next: Int) -> CPListItem {
            let item = CPListItem(text: title, detailText: nil)
            item.handler = { [weak self, weak list] _, complete in
                defer { complete() }
                guard let list else { return }
                self?.updateList(list, values: values, requestedPage: next, makeRow: makeRow)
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

#if os(iOS)
import SwiftUI
import InkAndEchoCore

extension EnvironmentValues {
    @Entry var hasDuoHinge = false
}

extension GeometryProxy {
    /// Geometry for layout, independent of the hinge angle or device idiom.
    func duoDivision(includeInactive: Bool = false) -> ReaderDivision? {
        #if !targetEnvironment(macCatalyst)
        #if DEBUG
        if let pose = ReaderDebugDuoPose.current {
            return pose.division(in: size, includeInactive: includeInactive)
        }
        #endif
        if #available(iOS 27.1, *),
           let region = reservedRegions(
               kind: .division,
               options: includeInactive ? .includeInactive : [],
               layoutDirectionBehavior: .fixed
           ).first {
            return ReaderDivision(frame: region.frame, isActive: region.isActive)
        }
        #endif
        return nil
    }

    var duoWindowSize: CGSize {
        CGSize(
            width: size.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: size.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
    }
}

#if !targetEnvironment(macCatalyst)
@available(iOS 27.1, *)
struct DuoHingeSnapshot: Sendable {
    let isAvailable: Bool
    let isFullyOpen: Bool
    let suggestsTent: Bool
    let angle: Double

    func deliver(_ action: @escaping @MainActor @Sendable (DuoHingeSnapshot) -> Void) {
        DispatchQueue.main.async { action(self) }
    }
}

@available(iOS 27.1, *)
extension View {
    func onDuoHingeChange(_ action: @escaping @MainActor @Sendable (DuoHingeSnapshot) -> Void) -> some View {
        onHingeChange { @Sendable _, context in
            let hinge = context.hinge
            let snapshot = DuoHingeSnapshot(
                isAvailable: hinge != nil,
                isFullyOpen: hinge?.status == .fullyOpen,
                suggestsTent: hinge?.status == .closed && (hinge?.angle.degrees ?? 0) > 0,
                angle: hinge?.angle.degrees ?? 180
            )
            snapshot.deliver(action)
        }
    }
}
#endif

enum ReaderDisplayArea: Equatable {
    case ordinary, inner, possibleOuter

    init(division: ReaderDivision?, window: CGSize, pageSize: CGSize) {
        if !ReaderSlot.isUsable(pageSize) || !ReaderSlot.isUsable(window) {
            self = .ordinary
        } else if division != nil {
            self = .inner
        } else if min(window.width, window.height) <= 490, max(window.width, window.height) <= 710 {
            // The outer display is 466 × 678 pt. Geometry only nominates a
            // candidate. Auto Bedside also requires a system hinge signal.
            self = .possibleOuter
        } else {
            self = .ordinary
        }
    }
}

struct ReaderDuoContinuity {
    struct Preferences: Equatable {
        let configuration: String
        let twoPages: ReaderTwoPages
        let paginated: Bool
        // Track changes to the request separately from whether the window can honor it.
        let sidebarRequested: Bool
    }

    struct Reflow {
        fileprivate let measurement: Int
        fileprivate let spread: Bool
        let isUnfolding: Bool
    }

    struct Anchor: Equatable {
        let segmentID: String
        let word: Int
    }

    struct Position {
        let anchor: Anchor
        let page: Int
        let placesPageOnRight: Bool
    }

    private struct Unfold {
        let deadline: ContinuousClock.Instant
        var allowsRightPage: Bool
        var followsNarration = true
    }

    private var lastDisplay: ReaderDisplayArea?
    private var lastPreferences: Preferences?
    private var measurement = 0
    private var unfold: Unfold?
    // A genuine inner division is sticky for the life of the reader.
    private var duoInnerSeen = false

    /// The adaptive pager is selected only by a genuine Duo inner division
    /// and stays selected through later outer or transient ordinary
    /// measurements. A compact window or possibleOuter alone never selects it.
    var usesAdaptivePager: Bool { duoInnerSeen }

    mutating func observe(
        _ slot: ReaderSlot, spread: Bool, didRestoreProgress: Bool, now: ContinuousClock.Instant = .now
    ) -> Reflow? {
        // A collapsed slot must leave the last observation and its pagination current.
        guard ReaderSlot.isUsable(slot.size) else { return nil }
        measurement &+= 1
        let display = slot.display
        if display == .inner { duoInnerSeen = true }
        let preferences = slot.duoPreferences
        if preferences != lastPreferences || unfold.map({ now > $0.deadline }) == true {
            cancelUnfold()
        }
        // An intermediate measurement may identify neither display.
        if display != .ordinary, display != lastDisplay {
            unfold = nil
            if lastDisplay == .possibleOuter, display == .inner, didRestoreProgress,
               let preferences, preferences == lastPreferences {
                // Accept brief single-page measurements while the inner frames settle.
                // Apply the deadline to observations, even if pagination finishes later.
                unfold = Unfold(
                    deadline: now.advanced(by: .seconds(1)),
                    allowsRightPage: preferences.paginated && preferences.twoPages != .never
                )
            }
            lastDisplay = display
        }
        if display == .inner && slot.sidebarExpanded { unfold?.allowsRightPage = false }
        // A transient ordinary frame carries no preferences but must not
        // clear the candidate's, so the first inner still matches them.
        if let preferences { lastPreferences = preferences }
        return Reflow(
            measurement: measurement, spread: spread,
            isUnfolding: display == .inner && unfold != nil
        )
    }

    func isCurrent(_ reflow: Reflow) -> Bool {
        measurement == reflow.measurement
    }

    mutating func cancelUnfold() {
        unfold = nil
    }

    /// Resolve against the replacement pages and settle the intent even when there is no destination.
    mutating func resolvePosition(
        for reflow: Reflow, didRestoreProgress: Bool, reading: Anchor?,
        narration: () -> Anchor?, pageIndex: (Anchor) -> Int?
    ) -> Position? {
        guard isCurrent(reflow) else { return nil }
        let transition = reflow.isUnfolding ? unfold : nil
        let placeOnRight = reflow.spread && transition?.allowsRightPage == true
        func resolve(_ anchor: Anchor) -> Position? {
            guard let page = pageIndex(anchor) else { return nil }
            return Position(anchor: anchor, page: page, placesPageOnRight: placeOnRight)
        }
        let narrated = didRestoreProgress && transition?.followsNarration == true ? narration() : nil
        let position = didRestoreProgress ? narrated.flatMap(resolve) ?? reading.flatMap(resolve) : nil
        if let transition {
            if position == nil || reflow.spread || !transition.allowsRightPage {
                cancelUnfold()
            } else {
                unfold?.followsNarration = false
            }
        }
        return position
    }
}

struct ReaderSlot: Equatable {
    let size: CGSize
    let leafWidth: CGFloat?
    let audioClearance: CGFloat?
    let display: ReaderDisplayArea
    let duoPreferences: ReaderDuoContinuity.Preferences?
    let sidebarExpanded: Bool
    /// The Duo spread centres its text between the page top and the player.
    var balancesText = false

    static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width >= 2 && size.height >= 2
    }
}

struct ReaderRailLayout {
    let usesRail: Bool
    let canExpand: Bool
    let expanded: Bool

    init(width: CGFloat, seated: Bool, prefersRail: Bool, hasSpine: Bool, sidebarRequested: Bool) {
        usesRail = !seated && (prefersRail || hasSpine) && width >= 520
        canExpand = usesRail && (hasSpine || width >= 700)
        expanded = canExpand && sidebarRequested
    }

    static func duoPanes(
        left: CGRect, right: CGRect, railOnRight: Bool, creaseIsActive: Bool
    ) -> (reading: CGRect, sidebar: CGRect, pendingSpread: CGRect?) {
        // Unfold restores the cover-screen page to the right side of the spread.
        (railOnRight ? left : right, railOnRight ? right : left, creaseIsActive ? right : nil)
    }
}

struct ReaderBedsideOverlay: View {
    let book: Book
    let palette: ReaderPalette
    let tracker: ActiveWordTracker
    let alignedPassage: (WordAnchor) -> Text?
    let alignedChapter: (WordAnchor?) -> (title: String?, progress: Double?)
    let close: () -> Void
    @Environment(AudioCoordinator.self) private var audio
    #if !targetEnvironment(macCatalyst)
    @State private var chapters: [AudiobookChapters.Chapter] = []
    @State private var audioSecond: TimeInterval = 0
    #endif

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let safe = geometry.duoDivision().map { $0.presentationRegion(in: bounds) } ?? bounds
            let word = tracker.current
            let chapter = currentChapter(word)
            ReaderBedsideFace(
                title: book.title, author: book.author, coverData: book.coverImageData,
                passage: word.flatMap(alignedPassage), chapterTitle: chapter.title,
                chapterProgress: chapter.progress, sleepRemaining: audio.sleepRemainingSeconds,
                isPlaying: audio.engine.state == .playing, palette: palette,
                togglePlayback: {
                    if audio.isLoaded(book) { audio.toggleReaderPlayback() }
                },
                close: close
            )
            .frame(width: safe.width, height: safe.height)
            .clipped()
            .position(x: safe.midX, y: safe.midY)
        }
        .background(palette.paper.ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
        #if !targetEnvironment(macCatalyst)
        .background {
            AudioTimeWatcher(engine: audio.engine, samplesAudibleSeconds: true) {
                audioSecond = audio.engine.audibleTime.rounded(.down)
            }
        }
        .task(id: chapterSource) {
            chapters = []
            guard let source = chapterSource else { return }
            let loaded = await source.load()
            guard !Task.isCancelled else { return }
            chapters = loaded
        }
        #endif
    }

    private func currentChapter(_ word: WordAnchor?) -> (title: String?, progress: Double?) {
        #if !targetEnvironment(macCatalyst)
        let time = audioSecond
        if let index = chapters.lastIndex(where: { $0.startSeconds <= time }) {
            let start = chapters[index].startSeconds
            let end = chapters.indices.contains(index + 1) ? chapters[index + 1].startSeconds : audio.engine.duration
            if end > start { return (chapters[index].title, (time - start) / (end - start)) }
        }
        #endif
        return alignedChapter(word)
    }

    #if !targetEnvironment(macCatalyst)
    private var chapterSource: CarPlayChapters? {
        guard audio.isLoaded(book), let url = book.audiobookFileURL, audio.engine.duration > 0 else { return nil }
        // The reader already has the aligned ebook chapter and word. This
        // lookup adds chapter marks from the audiobook or its sidecar.
        return CarPlayChapters(
            bookID: book.id, audioFileRevision: audio.audioFileRevision, audioURL: url,
            ebookURL: nil, alignmentURL: nil, duration: audio.engine.duration
        )
    }
    #endif
}

#if DEBUG && !targetEnvironment(macCatalyst)
enum ReaderDebugDuoPose: String {
    case flat, book, seated, tent

    static let current: Self? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-debugDuoPose"),
              arguments.indices.contains(index + 1) else { return nil }
        return Self(rawValue: arguments[index + 1])
    }()

    func division(in size: CGSize, includeInactive: Bool) -> ReaderDivision? {
        switch self {
        case .book:
            return ReaderDivision(frame: CGRect(x: size.width * 0.48 - 12, y: 0, width: 24, height: size.height))
        case .seated:
            return ReaderDivision(frame: CGRect(x: 0, y: size.height * 0.46 - 12, width: size.width, height: 24))
        case .flat where includeInactive:
            let isWide = size.width > size.height
            return ReaderDivision(frame: isWide
                ? CGRect(x: size.width / 2, y: 0, width: 0, height: size.height)
                : CGRect(x: 0, y: size.height / 2, width: size.width, height: 0), isActive: false)
        case .flat, .tent:
            return nil
        }
    }
}
#endif

/// The observer mounts beside the reader. No hinge value participates in page
/// geometry or in the identity of the page controller.
struct ReaderTentObserver: View {
    let outerLandscape: Bool
    let onChange: (Bool) -> Void
    @State private var hingeSuggestsTent = false

    var body: some View {
        hingeObservation
            .onChange(of: outerLandscape && hingeSuggestsTent, initial: true) { _, candidate in
                onChange(candidate)
            }
            .allowsHitTesting(false)
            // Hinge observation creates a host that VoiceOver can focus.
            .accessibilityRepresentation { EmptyView() }
    }

    @ViewBuilder
    private var hingeObservation: some View {
        #if !targetEnvironment(macCatalyst)
        #if DEBUG
        if let debug = ReaderDebugDuoPose.current {
            Color.clear.onAppear { hingeSuggestsTent = debug == .tent }
        } else {
            realHingeObservation
        }
        #else
        realHingeObservation
        #endif
        #else
        Color.clear
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    @ViewBuilder
    private var realHingeObservation: some View {
        if #available(iOS 27.1, *) {
            Color.clear.onDuoHingeChange { hinge in
                hingeSuggestsTent = hinge.suggestsTent
            }
        }
    }
    #endif
}

/// The spread's bookmark: a ribbon hanging from the top of the spine while
/// either leaf holds a bookmark, by the same page rule as the top-bar
/// button. Display only. The edge shading still follows the hinge angle.
struct ReaderHingeRibbon: View {
    struct Mark: Equatable {
        /// The spread's paragraphs, so a page turn is not read as an add.
        let page: [String]
        let bookmarked: Bool
    }

    let leaves: ReaderLeaves
    let palette: ReaderPalette
    let revealTop: CGFloat
    let mark: Mark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var amount: CGFloat = 0
    @State private var drop: CGFloat

    init(leaves: ReaderLeaves, palette: ReaderPalette, revealTop: CGFloat, mark: Mark) {
        self.leaves = leaves
        self.palette = palette
        self.revealTop = revealTop
        self.mark = mark
        _drop = State(initialValue: mark.bookmarked ? 1 : 0)
    }

    /// The top-bar button's rule: any paragraph starting on either leaf.
    static func mark(for page: ReaderBookmarkPage?, in annotations: [Annotation]) -> Mark {
        Mark(page: page?.locators ?? [], bookmarked: page.map { !$0.bookmarks(in: annotations).isEmpty } ?? false)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            hingeObservation
            edgeShade(leaves.left, leading: true)
            edgeShade(leaves.right, leading: false)

            let width = min(18, max(8, leaves.right.minX - leaves.left.maxX))
            let height = min(176, leaves.left.height * 0.40)
            // Kept in place while hidden so the lift-out can animate. The
            // fade keeps its shadow from showing below the title bar.
            ReaderRibbonShape()
                .fill(LinearGradient(
                    colors: [palette.accent, palette.accent.opacity(0.82), palette.accent, palette.ink.opacity(0.82)],
                    startPoint: .leading, endPoint: .trailing
                ))
                .frame(width: width, height: height)
                .shadow(color: .black.opacity(0.30), radius: 3, x: 2, y: 2)
                .position(x: leaves.spine, y: revealTop + height / 2)
                .offset(y: -(1 - drop) * height)
                .mask { Rectangle().padding(.top, revealTop) }
                .opacity(min(1, drop * 4))
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityRepresentation { EmptyView() }
        .onChange(of: mark) { old, new in
            let target: CGFloat = new.bookmarked ? 1 : 0
            // Added or removed on the same spread: drop in or lift out.
            // Turning to another spread, or Reduce Motion, just shows it.
            if old.page == new.page && !reduceMotion {
                withAnimation(.easeOut(duration: 0.28)) { drop = target }
            } else {
                drop = target
            }
        }
    }

    private func edgeShade(_ leaf: CGRect, leading: Bool) -> some View {
        let width = min(42, leaf.width * 0.12)
        let radius = 28 * amount
        return LinearGradient(
            colors: [palette.ink.opacity(0.22), .clear],
            startPoint: leading ? .leading : .trailing,
            endPoint: leading ? .trailing : .leading
        )
        .frame(width: width, height: leaf.height)
        .mask {
            UnevenRoundedRectangle(
                topLeadingRadius: leading ? radius : 0,
                bottomLeadingRadius: leading ? radius : 0,
                bottomTrailingRadius: leading ? 0 : radius,
                topTrailingRadius: leading ? 0 : radius
            )
        }
        .position(x: leading ? leaf.minX + width / 2 : leaf.maxX - width / 2, y: leaf.midY)
        .opacity(reduceMotion ? 0 : amount)
    }

    @ViewBuilder
    private var hingeObservation: some View {
        #if !targetEnvironment(macCatalyst)
        #if DEBUG
        if let pose = ReaderDebugDuoPose.current {
            Color.clear.onAppear { updateAngle(pose == .book ? 85 : 180) }
        } else {
            realHingeObservation
        }
        #else
        realHingeObservation
        #endif
        #else
        Color.clear
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    @ViewBuilder
    private var realHingeObservation: some View {
        if #available(iOS 27.1, *) {
            Color.clear.onDuoHingeChange { hinge in
                updateAngle(hinge.angle)
            }
        }
    }
    #endif

    private func updateAngle(_ degrees: Double) {
        withAnimation(.easeOut(duration: 0.14)) {
            amount = min(1, max(0, (150 - degrees) / 120))
        }
    }
}

private struct ReaderRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.60))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
#endif

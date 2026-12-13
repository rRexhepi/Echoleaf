#if os(iOS)
import SwiftUI
import UIKit
import InkAndEchoCore

extension ReaderView {
    var iosReaderLayout: some View {
        GeometryReader { geometry in
            // Geometry and the child views below can redraw independently of ReaderView.body.
            if book.isInLibrary {
                let layout = readerViewport(in: geometry)
                readerViewportContent(layout)
                    #if targetEnvironment(macCatalyst)
                    .onChange(of: commandLayout(for: layout), initial: true) { _, value in
                        macReaderCommandLayout = value
                    }
                    .background { macBookmarkCommand(commandLayout(for: layout)) }
                    #endif
                    .background {
                        ReaderTentObserver(outerLandscape: layout.outerLandscape) { duoTentCandidate = $0 }
                    }
            }
        }
        .background {
            #if targetEnvironment(macCatalyst)
            readerPalette.paper
                .ignoresSafeArea(.container, edges: [.leading, .trailing, .bottom])
                .background(readerPalette.paper.ignoresSafeArea())
            #else
            readerPalette.paper.ignoresSafeArea()
            #endif
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .ignoresSafeArea(.keyboard)
        .onAppear {
            if iosChromeHidden && UIAccessibility.isSwitchControlRunning {
                toggleReaderChrome()
            }
        }
        .sheet(isPresented: $iosShowChapterSheet) {
            if book.isInLibrary {
                readerContentsSheet
                    .presentationDetents([.medium, .large])
                    .presentationBackground(readerPalette.paper)
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var readerRunsOnMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    var readerUsesRail: Bool {
        readerRunsOnMac || horizontalSizeClass == .regular
    }

    private var readerTitleBarHeight: CGFloat { 50 }
    private var readerTitleBarInset: CGFloat { 10 }
    private var readerToolbarButtonSize: CGFloat { 44 }
    private var readerRailWidth: CGFloat { 52 }
    private var readerSidebarWidth: CGFloat { readerRunsOnMac ? 224 : 252 }

    private func readerViewport(in geometry: GeometryProxy) -> ReaderViewport {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let window = geometry.duoWindowSize
        let division = geometry.duoDivision(includeInactive: true).flatMap { division in
            division.split(bounds) == nil ? nil : division
        }
        let pageBounds = CGRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height - 44))
        let crease = division?.split(bounds, minimumGutter: division?.axis == .vertical ? 18 : 0)
        let seated = division?.isActive == true && division?.axis == .horizontal && crease != nil
        let spine = division?.axis == .vertical
            ? crease.map { ReaderLeaves(left: $0.first, right: $0.second) } : nil
        let railLayout = ReaderRailLayout(
            width: bounds.width, seated: seated, prefersRail: readerUsesRail,
            hasSpine: spine != nil, sidebarRequested: readerSidebarRequested
        )
        let expanded = railLayout.expanded
        let compactPanel = !seated && bounds.width >= 580 && (readerRunsOnMac || bounds.height < 520)

        let dedicatedDeck = seated ? crease?.second : nil
        var page = seated ? crease?.first ?? pageBounds : pageBounds
        var leaves: ReaderLeaves?
        var rail = page
        var railOnRight = false
        var expandedSidebar = expanded
        var singleLeaf: CGRect?

        if let spine, let candidate = division?.spread(
            in: pageBounds, minimumGutter: 18, railWidth: railLayout.usesRail ? readerRailWidth : 0
        ) {
            let left = CGRect(x: spine.left.minX, y: 0, width: spine.left.width, height: page.height)
            let right = CGRect(x: spine.right.minX, y: 0, width: spine.right.width, height: page.height)
            let wantSpread = readerWantsSpread(
                automatic: bounds.width > bounds.height, leafWidth: candidate.narrowestWidth, hasSpine: true
            )
            railOnRight = wantSpread && candidate.railOnRight
            let panes = ReaderRailLayout.duoPanes(
                left: left, right: right, railOnRight: railOnRight, creaseIsActive: division?.isActive == true
            )
            if expanded || (!wantSpread && division?.isActive == true) {
                page = panes.reading
                rail = panes.sidebar
                expandedSidebar = true
            } else if wantSpread {
                leaves = candidate
                rail = railOnRight
                    ? CGRect(x: pageBounds.maxX - readerRailWidth, y: left.minY,
                             width: readerRailWidth, height: left.height)
                    : left
                singleLeaf = panes.pendingSpread
            }
        } else if !seated {
            let sidebar = expanded ? readerRailWidth + 1 + readerSidebarWidth : 0
            page.origin.x += sidebar
            page.size.width -= sidebar
            rail.size.width = readerRailWidth + (expanded ? 1 + readerSidebarWidth : 0)
            if readerWantsSpread(
                automatic: readerRunsOnMac || (readerUsesRail && bounds.width > bounds.height),
                leafWidth: page.width / 2
            ) {
                let half = page.width / 2
                leaves = ReaderLeaves(
                    left: CGRect(x: 0, y: 0, width: half, height: page.height),
                    right: CGRect(x: half, y: 0, width: half, height: page.height)
                )
            }
        }

        let controlsLeaf = railOnRight && expandedSidebar ? page : spine.map { leaves?.right ?? $0.right }
        let controlsX = controlsLeaf?.minX ?? 0
        let controlsWidth = controlsLeaf?.width ?? bounds.width
        let footer = CGRect(x: controlsX, y: pageBounds.maxY, width: max(1, controlsWidth), height: 44)
        let deckTop = dedicatedDeck?.minY ?? page.minY
        let deck = CGRect(x: controlsX, y: deckTop, width: controlsWidth, height: max(1, footer.minY - deckTop))
        let titleY = dedicatedDeck?.minY ?? page.minY
        let title = CGRect(x: 0, y: titleY, width: bounds.width, height: readerTitleBarHeight)
        let display = ReaderDisplayArea(division: division, window: window, pageSize: page.size)
        let outerLandscape = display == .possibleOuter && window.width > window.height
        #if DEBUG && !targetEnvironment(macCatalyst)
        let debugTent = ReaderDebugDuoPose.current == .tent && window.width > window.height
        #else
        let debugTent = false
        #endif
        return ReaderViewport(
            page: page, rail: rail, title: title, deck: deck, footer: footer,
            leaves: leaves, spine: spine, singleLeaf: singleLeaf, display: display,
            seated: seated, usesRail: railLayout.usesRail, railOnRight: railOnRight, canExpandRail: railLayout.canExpand,
            expanded: expandedSidebar, sidebarExpanded: expanded,
            compactPanel: compactPanel && spine == nil, outerLandscape: outerLandscape || debugTent
        )
    }

    private func readerViewportContent(_ layout: ReaderViewport) -> some View {
        ZStack(alignment: .topLeading) {
            iosPageContent(layout)
                .readerFrame(in: layout.page)
            if let leaves = layout.leaves, layout.spine != nil, flatBoundariesUseSpread {
                let adaptiveSinglePage = commandLayout(for: layout).adaptiveSinglePage
                ReaderBookmarkState(
                    annotationRevision: annotationRevision,
                    resolvePage: { bookmarkPage(adaptiveSinglePage: adaptiveSinglePage) }
                ) { page in
                    ReaderHingeRibbon(
                        leaves: leaves,
                        palette: readerPalette,
                        revealTop: iosChromeHidden ? 0 : max(0, layout.title.maxY - layout.page.minY),
                        mark: ReaderHingeRibbon.mark(for: page, in: book.isInLibrary ? book.annotations : [])
                    )
                }
                .readerFrame(in: layout.page)
            }
            if layout.usesRail && (!iosChromeHidden || (layout.expanded && layout.spine != nil)) {
                let top = iosChromeHidden ? 0 : readerTitleBarHeight
                readerRail(canExpand: layout.canExpandRail, expanded: layout.expanded,
                           onRight: layout.railOnRight,
                           sidebarWidth: layout.spine == nil ? readerSidebarWidth : layout.rail.width - readerRailWidth - 1)
                    .readerFrame(in: CGRect(
                        x: layout.rail.minX, y: layout.rail.minY + top,
                        width: layout.expanded ? layout.rail.width : readerRailWidth, height: max(1, layout.rail.height - top)
                    ))
                    // Visual order: a left rail before the page. On the right,
                    // the rail follows the page; an open sidebar there also
                    // follows the player and footer, which sit under the left page.
                    .accessibilitySortPriority(layout.railOnRight ? (layout.expanded ? -1 : 1) : 3)
            }
            readerBottomOverlay(
                canExpandRail: layout.canExpandRail, compactPanel: layout.compactPanel, seated: layout.seated,
                reservesExpandedDeck: reservesExpandedDeck(in: layout),
                overlaysSpread: layout.spine != nil && layout.leaves != nil
            )
            .frame(maxWidth: .infinity)
            .padding(.top, layout.seated && !iosChromeHidden ? readerTitleBarHeight : 0)
            .readerFrame(in: layout.deck, alignment: layout.seated ? .center : .bottom)
            if !iosChromeHidden {
                readerTitleBar(
                    canExpandRail: layout.canExpandRail,
                    spine: layout.spine,
                    adaptiveSinglePage: commandLayout(for: layout).adaptiveSinglePage,
                    popoverMaxHeight: layout.seated ? max(44, layout.deck.height - readerTitleBarHeight - 28) : nil
                )
                .readerFrame(in: layout.title)
                .accessibilitySortPriority(layout.seated ? 1 : 4)
            }
            if chromeAutoHide.showsHint {
                Text(readerRunsOnMac
                     ? "Click the middle of the page to show or hide the controls."
                     : "Tap the middle of the page to show or hide the controls.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(readerPalette.ink)
                    .padding(10)
                    .background(readerPalette.chrome, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 16)
                    .padding(.top, iosChromeHidden || layout.seated ? 8 : readerTitleBarHeight + 8)
                    .readerFrame(in: layout.leaves?.left ?? layout.page, alignment: .top)
                    .allowsHitTesting(false)
            }
            readerProgressFooter
                .readerFrame(in: layout.footer)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func reservesExpandedDeck(in layout: ReaderViewport) -> Bool {
        // In a spread, the expanded deck overlays the right leaf. Keep its
        // height out of the slot so expanding it preserves both pages.
        layout.spine != nil && layout.leaves == nil && book.audiobookFileURL != nil
    }

    private func commandLayout(for layout: ReaderViewport) -> ReaderCommandLayout {
        ReaderCommandLayout(
            adaptiveSinglePage: readerUsesAdaptivePager && layout.leaves == nil,
            canExpandRail: layout.canExpandRail
        )
    }

    /// The root viewport measures the slot independently of UIKit curl children.
    private func iosPageContent(_ layout: ReaderViewport) -> some View {
        // Brief 40 C17: only the Duo spread balances the text. It travels
        // with the slot, so the first measured pages already draw balanced.
        let balancesText = layout.spine != nil && layout.leaves != nil && paginated
        let slot = ReaderSlot(
            size: CGSize(width: layout.page.width.rounded(.down), height: layout.page.height.rounded(.down)),
            leafWidth: layout.leaves?.narrowestWidth.rounded(.down),
            // Both leaves share a page sequence, so its height must fit the right leaf.
            audioClearance: layout.seated ? 0 : attachedAudioClearance(
                reservingExpandedDeck: reservesExpandedDeck(in: layout)
            ),
            display: layout.display,
            duoPreferences: Self.slotCarriesDuoPreferences(
                adaptiveSelected: readerUsesAdaptivePager, display: layout.display,
                candidateContinuity: duoContinuityEnabled
            ) ? duoLayoutPreferences : nil,
            sidebarExpanded: layout.sidebarExpanded,
            balancesText: balancesText
        )
        // Where the expanded player begins on the right leaf, when it shows there.
        let coveredFrom = balancesText && !iosChromeHidden && readerExpandedDeckHeight > 0
            ? layout.page.height - readerExpandedDeckHeight : nil
        return pageSlot(layout)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .onChange(of: coveredFrom, initial: true) { _, top in
                if playerCover.coveredFrom != top { playerCover.coveredFrom = top }
            }
            .onChange(of: slot, initial: true) { _, observed in
                // Record each continuity slot synchronously, before a new
                // slot can supersede it or the cancellable task below can
                // discard the first inner measurement. Only the pagination
                // work is asynchronous.
                if observed.duoPreferences != nil { updateReaderGeometry(observed) }
            }
            .task(id: slot) {
                guard slot.duoPreferences == nil else { return }
                if paginationRevision != 0 && Self.debouncesOrdinaryResize {
                    // Ordinary windows use live UIKit sizing while the page
                    // sequence waits for the resize to settle.
                    do { try await Task.sleep(for: .milliseconds(150)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                updateReaderGeometry(slot)
            }
        .background(readerPalette.paper)
        #if targetEnvironment(macCatalyst)
        .focusable()
        .focusEffectDisabled()
        .focused($pageFocused)
        .onAppear { pageFocused = true }
        .onChange(of: readerPresentationActive) { _, presenting in
            if !presenting { pageFocused = true }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .pageUp, .pageDown]) { press in
            guard !readerPresentationActive, isUnmodifiedReaderKey(press) else { return .ignored }
            guard paginated else {
                markReaderScrollInteraction()
                return .ignored
            }
            return turnPage(for: press.key, using: iosFlipController) ? .handled : .ignored
        }
        .onKeyPress(keys: [.escape]) { press in
            guard isUnmodifiedReaderKey(press) else { return .ignored }
            return handleReaderEscape() ? .handled : .ignored
        }
        #else
        .background { readerKeyboardShortcuts(layout) }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading page")
        // Read the page between the left and right rail priorities.
        .accessibilitySortPriority(2)
        .accessibilityAction(named: Text(iosChromeHidden ? "Show reader controls" : "Hide reader controls")) {
            toggleReaderChrome()
        }
        .accessibilityAction(.escape) {
            if !readerPresentationActive { toggleReaderChrome() }
        }
        .accessibilityAction(.magicTap) {
            if !readerPresentationActive && canToggleReaderPlayback { audio.toggleReaderPlayback() }
        }
        .modifier(ReaderPageScrollAction(scroll: readerPageScroll(spread: readerTurnsBySpread(layout))))
    }

    /// The page turn an assistive technology's scroll makes, none while
    /// scrolling or while a presentation covers the page. The pager's turn
    /// is looked up at swipe time: a page is built before its pager
    /// publishes the turn, and outlives a pager that is built again.
    private func readerPageScroll(spread: Bool) -> ReaderPageScroll? {
        guard paginated else { return nil }
        return .turning(
            by: { readerPresentationActive ? nil : (spread ? iosSpreadFlipController : iosFlipController) },
            announcement: { readerPageAnnouncement }
        )
    }

    /// Whether the spread's own controller turns the page: while the
    /// adaptive spread shows.
    private func readerTurnsBySpread(_ layout: ReaderViewport) -> Bool {
        readerUsesAdaptivePager && flatBoundariesUseSpread && layout.leaves != nil
    }

    /// The turn an edge tap or a key makes.
    private func readerPageFlip(_ layout: ReaderViewport) -> ((Bool) -> Bool)? {
        readerTurnsBySpread(layout) ? iosSpreadFlipController : iosFlipController
    }

    /// What VoiceOver says once its scroll has turned the page.
    private var readerPageAnnouncement: String {
        let segmentID = selectedSegmentID ?? currentSegment?.id ?? ""
        let page = flatGlobalIndex(segmentID: segmentID, pageIdx: currentPageIndex) + 1
        return "Page \(page) of \(max(flatTotalPages, 1))"
    }

    @ViewBuilder
    private func pageSlot(_ layout: ReaderViewport) -> some View {
        if loadingSegments || readerIsPreparingPages {
            ProgressView()
                .tint(readerPalette.accent)
                .padding(.top, 80)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background { idlePaper }
        } else if let loadError {
            Text(loadError)
                .font(.callout)
                .foregroundStyle(readerPalette.ink)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background { idlePaper }
        } else if paginated && flatTotalPages > 0 {
            curlSurface(layout)
        } else if let segment = currentSegment, !paginated {
            // Resolve bookmarks against the text visible between the controls.
            // In the seated layout both bars are below the reading pane.
            scrollView(segment: segment, bookmarkInsets: EdgeInsets(
                top: layout.seated ? 0 : readerTitleBarHeight, leading: 0,
                bottom: layout.seated ? 0 : readerExpandedDeckHeight, trailing: 0
            ))
        } else {
            Group {
                if currentSegment != nil {
                    ProgressView().tint(readerPalette.accent)
                } else {
                    Text("No chapters available").foregroundStyle(readerPalette.muted)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { idlePaper }
        }
    }

    private var idlePaper: some View {
        readerPalette.paper.onTapGesture(perform: tapReaderPage)
    }

    @ViewBuilder
    private func curlSurface(_ layout: ReaderViewport) -> some View {
        if readerUsesAdaptivePager {
            adaptiveCurlSurface(layout)
        } else {
            legacyCurlSurface
        }
    }

    private var legacyCurlSurface: some View {
        let identity = curlIdentity
        #if targetEnvironment(macCatalyst)
        let animate = animationsEnabled
        #else
        let animate: Bool
        if #available(iOS 27.1, *) {
            animate = Self.nativeCurlAnimations(
                userAnimations: animationsEnabled, reduceMotion: readerReduceMotion, foldsReduceMotion: true)
        } else {
            animate = animationsEnabled
        }
        #endif
        return PageCurlReaderContainer(
            totalPages: flatTotalPages,
            currentIndex: iosCurlBinding(identity: identity),
            useSpread: identity.useSpread,
            paperColor: UIColor(readerPalette.paper),
            pageBuilder: { iosBuildPage(at: $0, identity: identity) },
            fillerBuilder: { AnyView(readerPaper(at: $0, useSpread: identity.useSpread)) },
            flipController: $iosFlipController,
            animationsEnabled: animate,
            turnActivityChanged: { followState.setCurl(.legacy, turning: $0) }
        )
        .id(identity)
        #if targetEnvironment(macCatalyst)
        .overlay(alignment: .leading) {
            if !iosChromeHidden { desktopPageButton(forward: false, identity: identity) }
        }
        .overlay(alignment: .trailing) {
            if !iosChromeHidden { desktopPageButton(forward: true, identity: identity) }
        }
        #endif
    }

    private var readerUsesAdaptivePager: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        #if DEBUG
        if ReaderDebugDuoPose.current != nil { return true }
        #endif
        // A hardware signal prepares both pagers on the outer screen.
        // A division also confirms the device if geometry arrives first.
        if #available(iOS 27.1, *) {
            return Self.adaptivePagerSelected(hasHinge: hasDuoHinge, hasSeenDivision: duoAdaptivePagerSelected)
        }
        return false
        #endif
    }

    static func adaptivePagerSelected(hasHinge: Bool, hasSeenDivision: Bool) -> Bool {
        hasHinge || hasSeenDivision
    }

    /// A genuine division can arrive before hinge discovery. Compact sizing
    /// alone cannot put a regular iPhone or a Stage Manager window on this path.
    static func slotCarriesDuoPreferences(
        adaptiveSelected: Bool, display: ReaderDisplayArea, candidateContinuity: Bool
    ) -> Bool {
        adaptiveSelected || (candidateContinuity && display == .inner)
    }

    private var duoContinuityEnabled: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        #if DEBUG
        if ReaderDebugDuoPose.current != nil { return true }
        #endif
        if #available(iOS 27.1, *) { return true }
        return false
        #endif
    }

    private static var debouncesOrdinaryResize: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        if #available(iOS 27.1, *) { return true }
        return false
        #endif
    }

    /// The effective animation policy for the native curl route. Ordinary
    /// iOS 27.1+ folds the system Reduce Motion preference into the user
    /// setting, matching the adaptive pager; the older iOS and Catalyst
    /// routes keep the plain user setting.
    static func nativeCurlAnimations(userAnimations: Bool, reduceMotion: Bool, foldsReduceMotion: Bool) -> Bool {
        userAnimations && (!foldsReduceMotion || !reduceMotion)
    }

    /// Retain both native controllers across posture changes. The spread
    /// controller's bounds move so its midpoint stays on the physical hinge.
    private func adaptiveCurlSurface(_ layout: ReaderViewport) -> some View {
        let identity = curlIdentity
        let leaves = identity.useSpread ? layout.leaves : nil
        let raw = iosCurlBinding(identity: identity)
        let version = ReaderCurlContentVersion(
            identity: identity, leaves: leaves, singleLeaf: layout.singleLeaf, pairing: readerPagePairing
        )
        let gutter = layout.spine.map { $0.left.maxX...$0.right.minX }
        let animate = animationsEnabled && !readerReduceMotion
        return ZStack {
            PageCurlReaderContainer(
                totalPages: leaves == nil ? flatTotalPages : 0,
                currentIndex: raw,
                useSpread: false,
                paperColor: UIColor(readerPalette.paper),
                pageBuilder: { index in
                    let page = iosBuildPage(at: index, identity: identity)
                    if let leaf = layout.singleLeaf {
                        // A new crease took effect before its measured spread did.
                        return AnyView(page.clippedReaderFrame(in: leaf))
                    }
                    return page
                },
                fillerBuilder: { _ in AnyView(readerPalette.paper.accessibilityHidden(true)) },
                flipController: $iosFlipController,
                animationsEnabled: animate,
                contentVersion: version,
                protectedHorizontalRange: layout.page.minX == 0 ? gutter : nil,
                turnActivityChanged: { followState.setCurl(.adaptiveSingle, turning: $0) }
            )
            .opacity(leaves == nil ? 1 : 0)
            .allowsHitTesting(leaves == nil)
            .accessibilityHidden(leaves != nil)

            adaptiveSpread(layout, version: version, raw: raw, animate: animate)
                .opacity(leaves != nil ? 1 : 0)
                .allowsHitTesting(leaves != nil)
                .accessibilityHidden(leaves == nil)
        }
    }

    private func adaptiveSpread(
        _ layout: ReaderViewport, version: ReaderCurlContentVersion, raw: Binding<Int>, animate: Bool
    ) -> some View {
        let viewport = CGRect(origin: .zero, size: layout.page.size)
        let leaves = version.leaves
        let canvas = layout.spine == nil ? nil : leaves.map {
            ReaderCurlCanvas(viewport: viewport, leftPaper: $0.left, rightPaper: $0.right)
        }
        let frame = canvas?.frame ?? viewport
        let pairing = version.pairing
        let slots = Binding(
            get: { pairing.curlSlot(forPage: raw.wrappedValue) },
            set: { raw.wrappedValue = max(0, pairing.page(atCurlSlot: $0)) }
        )
        let buildPage: (Int) -> AnyView = { slot in
            let index = pairing.page(atCurlSlot: slot)
            guard let canvas, let leaves else {
                return iosBuildPage(at: index, identity: version.identity, paperSide: slot)
            }
            let left = slot.isMultiple(of: 2)
            let inset = left && leaves.leftRailMargin > 0 ? leaves.leftContent : nil
            // The expanded player overlays the lower right leaf without
            // repaginating: what it covers leaves the VoiceOver order. Built
            // pages are kept, so their rows read the cover as it changes.
            let page = iosBuildPage(
                at: index, identity: version.identity, paperSide: slot, contentFrame: inset,
                playerCover: left || layout.spine == nil ? nil : playerCover
            )
            return AnyView(GeometryReader { _ in
                page.clippedReaderFrame(in: left ? canvas.leftPage : canvas.rightPage)
            }
            .background(alignment: left ? .trailing : .leading) {
                // Each opaque native half carries its part of the crease.
                readerPalette.line.opacity(0.35)
                    .frame(width: canvas.gutter.width / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            })
        }
        return ZStack(alignment: .topLeading) {
            PageCurlReaderContainer(
                totalPages: leaves == nil ? 0 : pairing.curlSlot(forPage: flatTotalPages),
                currentIndex: slots,
                useSpread: true,
                paperColor: UIColor(readerPalette.paper),
                pageBuilder: buildPage,
                fillerBuilder: { slot in
                    if canvas != nil { return buildPage(slot) }
                    return AnyView(readerPaper(at: slot, useSpread: true))
                },
                flipController: $iosSpreadFlipController,
                animationsEnabled: animate,
                contentVersion: version,
                curlCanvas: canvas,
                turnActivityChanged: { followState.setCurl(.adaptiveSpread, turning: $0) }
            )
            .readerFrame(in: frame)
            if let canvas {
                spreadTurnStrip(canvas.leadingTurnStrip, forward: false)
                spreadTurnStrip(canvas.trailingTurnStrip, forward: true)
            }
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func spreadTurnStrip(_ strip: CGRect, forward: Bool) -> some View {
        // VoiceOver still stopped on the strip, hidden or not, as an
        // unlabelled "Actions available", and Switch Control reads the same
        // tree. Both turn pages by the page's scroll action instead.
        if ReaderSpreadTurnStrip.isOffered(in: strip, voiceOver: voiceOverEnabled, switchControl: switchControlEnabled) {
            // The inset sits below the rail and outside UIKit's live curl.
            ReaderSpreadTurnStrip(forward: forward) { _ = iosSpreadFlipController?($0) }
                .readerFrame(in: strip)
        }
    }

    private var curlIdentity: ReaderCurlIdentity {
        ReaderCurlIdentity(
            revision: paginationRevision,
            useSpread: flatBoundariesUseSpread,
            totalPages: flatTotalPages,
            annotationRevision: annotationRevision,
            readAlongMode: readAlongMode.rawValue,
            hasAlignment: alignmentMap != nil,
            alignmentFileRevision: displayedAlignmentFileRevision,
            paletteKey: readerPaletteKey
        )
    }

    private func iosCurlBinding(identity: ReaderCurlIdentity) -> Binding<Int> {
        Binding(
            get: {
                let segmentID = selectedSegmentID ?? currentSegment?.id ?? ""
                return flatGlobalIndex(segmentID: segmentID, pageIdx: currentPageIndex)
            },
            set: { newGlobal in
                // UIKit can deliver a completed turn after reflow has remapped
                // the reading anchor into a different flat sequence.
                guard paginated, identity == curlIdentity,
                      let mapping = flatSegmentAndPage(forGlobalIndex: newGlobal) else { return }
                if mapping.segmentID != selectedSegmentID || mapping.pageIdx != currentPageIndex {
                    cancelDuoUnfold()
                }
                if mapping.segmentID != selectedSegmentID {
                    // Across a chapter boundary both leaves can be page zero.
                    if mapping.pageIdx == currentPageIndex { readerDidTurnPage() }
                    isRestoringProgress = true
                    selectedSegmentID = mapping.segmentID
                }
                currentPageIndex = mapping.pageIdx
            }
        )
    }

    private func iosBuildPage(
        at globalIndex: Int, identity: ReaderCurlIdentity, paperSide: Int? = nil, contentFrame: CGRect? = nil,
        playerCover: ReaderPlayerCover? = nil
    ) -> AnyView {
        let paper = readerPaper(at: paperSide ?? globalIndex, useSpread: paperSide != nil || identity.useSpread)
        guard identity == curlIdentity,
              (0..<flatTotalPages).contains(globalIndex),
              let mapping = flatSegmentAndPage(forGlobalIndex: globalIndex),
              let segment = readerDisplaySegment(for: mapping.segmentID)
        else { return AnyView(paper) }
        let pages = paginatedPages(for: segment)
        guard pages.indices.contains(mapping.pageIdx) else { return AnyView(paper) }

        let content = pageSurface(
            segment: segment, page: pages[mapping.pageIdx], pageIndex: mapping.pageIdx, playerCover: playerCover
        )
        return AnyView(
            Group {
                if let contentFrame { content.clippedReaderFrame(in: contentFrame) }
                else { content }
            }
            .background { paper }
            // A paragraph forwards a three-finger swipe to its own pager's turn.
            .environment(\.readerPageScroll, readerPageScroll(spread: paperSide != nil))
        )
    }

    private func readerPaper(at index: Int, useSpread: Bool) -> some View {
        let isLeft = index.isMultiple(of: 2)
        return GeometryReader { geometry in
            readerPalette.paper
                .onTapGesture { location in
                    // Keep the outer turn zones free. Text and controls
                    // layered over this backing surface own their own taps.
                    let edge = PageCurlReaderContainer.edgeTapWidth
                    if (!useSpread || isLeft) && location.x < edge { return }
                    if (!useSpread || !isLeft) && location.x > geometry.size.width - edge { return }
                    tapReaderPage()
                }
                .overlay(alignment: isLeft ? .trailing : .leading) {
                    if useSpread {
                        LinearGradient(
                            colors: [.clear, readerPalette.line],
                            startPoint: isLeft ? .leading : .trailing,
                            endPoint: isLeft ? .trailing : .leading
                        )
                        .frame(width: 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
        }
    }

    private func turnPage(for key: KeyEquivalent, using flip: ((Bool) -> Bool)?) -> Bool {
        let forward: [KeyEquivalent] = [.rightArrow, .downArrow, .pageDown, .space]
        return flip?(forward.contains(key)) == true
    }

    private func handleReaderEscape() -> Bool {
        // The phone's compact sheet leaves the page interactive, so Escape
        // can arrive here while the sheet is on screen.
        if showTypographyPopover {
            dismissTypographyLevel()
            return true
        }
        guard !readerPresentationActive else { return false }
        toggleReaderChrome()
        return true
    }

    #if targetEnvironment(macCatalyst)
    private func isUnmodifiedReaderKey(_ press: KeyPress) -> Bool {
        press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty
    }
    #else
    /// Hardware keys on iPhone and iPad. These are shortcuts rather than page
    /// focus: a focused page makes iOS raise the software keyboard whenever a
    /// menu opens over it. A disabled shortcut leaves the key to the system,
    /// which scrolls the page in scrolling mode.
    private func readerKeyboardShortcuts(_ layout: ReaderViewport) -> some View {
        let commands = commandLayout(for: layout)
        let flip = readerPageFlip(layout)
        return Group {
            ForEach(
                [KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow, .pageUp, .pageDown], id: \.character
            ) { key in
                Button("Turn page") { _ = turnPage(for: key, using: flip) }
                    .keyboardShortcut(key, modifiers: [])
                    .disabled(readerPresentationActive || !paginated)
            }
            Button("Toggle reader controls") { _ = handleReaderEscape() }
                .keyboardShortcut(.escape, modifiers: [])
                // The custom theme editor is a modal over the reading settings and
                // handles its own Escape.
                .disabled(showCustomTypographyEditorActive || (readerPresentationActive && !showTypographyPopover))
            Button("Play or pause") {
                if canToggleReaderPlayback { audio.toggleReaderPlayback() }
                else { _ = turnPage(for: .space, using: flip) }
            }
            .keyboardShortcut(.space, modifiers: [])
            .buttonRepeatBehavior(.disabled)
            .disabled(readerPresentationActive || (!canToggleReaderPlayback && !paginated))
            if UIDevice.current.userInterfaceIdiom == .pad {
                // Its own view, so only this shortcut observes the visible page.
                ReaderBookmarkState(
                    annotationRevision: annotationRevision,
                    resolvePage: { bookmarkPage(adaptiveSinglePage: commands.adaptiveSinglePage) }
                ) { page in
                    Button(isBookmarked(page) ? "Remove Bookmark" : "Bookmark This Page") {
                        bookmarkCurrentPage(adaptiveSinglePage: commands.adaptiveSinglePage)
                    }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(readerPresentationActive || page?.firstLocator == nil)
                }
                Button("Show Bookmarks & Notes") { showBookmarks(canExpandRail: commands.canExpandRail) }
                    .keyboardShortcut("b", modifiers: [.option, .command])
                    .disabled(readerPresentationActive || loadingSegments || currentSegment == nil)
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
    #endif

    #if targetEnvironment(macCatalyst)
    private func macBookmarkCommand(_ commands: ReaderCommandLayout) -> some View {
        ReaderBookmarkState(
            annotationRevision: annotationRevision,
            resolvePage: { bookmarkPage(adaptiveSinglePage: commands.adaptiveSinglePage) }
        ) { page in
            let enabled = !readerPresentationActive && page?.firstLocator != nil
            Color.clear.focusedSceneValue(\.readerBookmarkCommand, ReaderBookmarkCommand(
                title: isBookmarked(page) ? "Remove Bookmark" : "Bookmark This Page",
                action: enabled ? { bookmarkCurrentPage(adaptiveSinglePage: commands.adaptiveSinglePage) } : nil
            ))
        }
    }

    private func desktopPageButton(forward: Bool, identity: ReaderCurlIdentity) -> some View {
        let current = iosCurlBinding(identity: identity).wrappedValue
        let next = identity.useSpread ? (current / 2) * 2 + 2 : current + 1
        let label = forward ? "Next page" : "Previous page"
        return readerIconButton(forward ? "chevron.right" : "chevron.left", label: label, size: 24) {
            _ = iosFlipController?(forward)
            pageFocused = true
        }
        .disabled(forward ? next >= flatTotalPages : current < (identity.useSpread ? 2 : 1))
    }
    #endif

    private func readerTitleBar(
        canExpandRail: Bool, spine: ReaderLeaves?, adaptiveSinglePage: Bool, popoverMaxHeight: CGFloat?
    ) -> some View {
        let gap = spine.map { $0.right.minX - $0.left.maxX } ?? 0
        return HStack(spacing: gap) {
            HStack(spacing: 0) {
                readerIconButton("chevron.left", label: "Library") { iosDismiss() }
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(readerPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, readerTitleBarInset)
            .frame(width: spine?.left.width)
            HStack(spacing: 0) {
                ReaderBookmarkState(
                    annotationRevision: annotationRevision,
                    resolvePage: { bookmarkPage(adaptiveSinglePage: adaptiveSinglePage) }
                ) { page in
                    readerBookmarkButton(page)
                }
                readerTitleActions(
                    canExpandRail: canExpandRail, popoverMaxHeight: popoverMaxHeight,
                    popoverMaxWidth: spine.map { max(44, $0.right.width - 24) }
                )
            }
            .padding(.trailing, readerTitleBarInset)
            .frame(width: spine?.right.width, alignment: .trailing)
        }
        .frame(height: readerTitleBarHeight)
        .background(readerPalette.chrome)
        .background(readerPalette.paper)
        .overlay(alignment: .bottom) { readerChromeRule.frame(height: 1) }
    }

    /// The page rule: filled when any paragraph that starts on the visible
    /// page or spread is bookmarked.
    func isBookmarked(_ page: ReaderBookmarkPage?) -> Bool {
        book.isInLibrary && ReaderHingeRibbon.mark(for: page, in: book.annotations).bookmarked
    }

    private func readerBookmarkButton(_ page: ReaderBookmarkPage?) -> some View {
        let bookmarked = isBookmarked(page)
        // The system glyph, filled in the theme's bookmark colour.
        return readerIconButton(
            bookmarked ? "bookmark.fill" : "bookmark",
            label: bookmarked ? "Remove bookmark" : "Bookmark this page",
            size: readerToolbarButtonSize,
            tint: bookmarked ? readerPalette.bookmark.swiftUIColor : nil
        ) {
            if let page { togglePageBookmark(on: page) }
        }
        .disabled(page?.firstLocator == nil)
        .accessibilityIdentifier("reader.bookmark.page")
    }

    @ViewBuilder
    private func readerTitleActions(canExpandRail: Bool, popoverMaxHeight: CGFloat?, popoverMaxWidth: CGFloat?) -> some View {
            typographyPopover(
                on: typographyButton
                    .buttonStyle(ReaderTypographyToolbarStyle(palette: readerPalette, size: readerToolbarButtonSize)),
                maxHeight: popoverMaxHeight, maxWidth: popoverMaxWidth
            )
            readerIconButton("list.bullet", label: "Contents", size: readerToolbarButtonSize) {
                if canExpandRail { iosSidebarVisible.toggle() }
                else { iosShowChapterSheet = true }
            }
            readerIconButton("ellipsis", label: "Reader options", size: readerToolbarButtonSize) { showReaderOptions = true }
                .popover(isPresented: $showReaderOptions, arrowEdge: .top) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Button("All annotations", systemImage: "list.bullet.indent") {
                                closeReaderOptions { showAnnotationsSheet = true }
                            }
                            if book.isInLibrary, book.audiobookFileURL != nil {
                                audioSyncActions
                                readerPalette.line.frame(height: 1)
                            }
                            Button("Settings", systemImage: "gearshape") {
                                closeReaderOptions { iosShowSettings = true }
                            }
                        }
                        .buttonStyle(ReaderOptionButtonStyle(palette: readerPalette))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            readerOptionsHeight = $0
                        }
                    }
                    .frame(width: min(280, popoverMaxWidth ?? 280), height: min(readerOptionsHeight, popoverMaxHeight ?? 400))
                    .background(readerPalette.paper)
                    .presentationBackground(readerPalette.paper)
                    .presentationCompactAdaptation(.popover)
                    .readerAppearance(readerPalette)
                    .onDisappear {
                        guard let action = readerOptionAction else { return }
                        readerOptionAction = nil
                        Task { @MainActor in
                            if book.isInLibrary { action() }
                        }
                    }
                }
    }

    private func readerRail(canExpand: Bool, expanded: Bool, onRight: Bool, sidebarWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            if expanded && onRight {
                sidebarTabContent()
                    .frame(width: max(1, sidebarWidth))
                readerChromeRule.frame(width: 1)
            }
            VStack(spacing: 4) {
                ForEach(SidebarTab.allCases, id: \.self) { tab in
                    readerIconButton(readerRailIcon(for: tab), label: tab.rawValue.capitalized) {
                        sidebarTab = tab
                        if canExpand { iosSidebarVisible = true }
                        else { iosShowChapterSheet = true }
                    }
                    .background(expanded && sidebarTab == tab ? readerPalette.line : .clear, in: .rect(cornerRadius: 8))
                    .accessibilityAddTraits(expanded && sidebarTab == tab ? [.isSelected] : [])
                }
                Spacer(minLength: 0)
            }
            .frame(width: readerRailWidth)
            .padding(.top, 12)
            if expanded && !onRight {
                readerChromeRule.frame(width: 1)
                sidebarTabContent()
                    .frame(width: max(1, sidebarWidth))
            }
        }
        .background(expanded ? Color.clear : readerPalette.chrome)
        .background(readerPalette.paper)
        .overlay(alignment: onRight ? .leading : .trailing) { readerChromeRule.frame(width: 1) }
    }

    private func readerRailIcon(for tab: SidebarTab) -> String {
        switch tab {
        case .chapters: "list.bullet"
        case .bookmarks: "bookmark"
        case .highlights: "highlighter"
        case .notes: "text.bubble"
        }
    }

    private func readerIconButton(
        _ symbol: String, label: String, size: CGFloat = 44, tint: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { readerIcon(symbol, size: size, tint: tint) }
            .readerButtonStyle(ink: readerPalette.ink)
            .accessibilityLabel(label)
            .help(label)
    }

    private func readerIcon(_ symbol: String, size: CGFloat, tint: Color? = nil) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size < 44 ? 11 : 16, weight: .semibold))
            .foregroundStyle(tint ?? readerPalette.accent)
            .frame(width: size, height: min(size + 6, 44))
            .contentShape(Rectangle())
    }

    private var readerContentsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(book.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(readerPalette.ink)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("reader.contents.title")
            sidebarTabBar
            readerChromeRule.frame(height: 1)
            sidebarTabContent(onNavigate: { iosShowChapterSheet = false })
        }
        .background(readerPalette.paper)
    }

    private var readerChromeRule: some View { readerPalette.line.allowsHitTesting(false) }

    private func readerBottomOverlay(
        canExpandRail: Bool, compactPanel: Bool, seated: Bool, reservesExpandedDeck: Bool, overlaysSpread: Bool
    ) -> some View {
        let showSwitch = !seated && iosChromeHidden && attachProgress == nil && showSwitchToAudioBar
        let committedClearance = committedAudioClearance
        let deckIsReady = !reservesExpandedDeck
            || (readerExpandedDeckHeight > 0 && readerExpandedDeckHeight <= committedClearance)
        let hideReservedDeck = reservesExpandedDeck && iosChromeHidden
            && attachProgress == nil && audioLoadErrorMessage == nil
        // On the Duo spread the deck overlays the right leaf; its height
        // tells which of that leaf's rows it covers.
        let measuresDeckHeight = reservesExpandedDeck || !paginated || overlaysSpread
        return ReaderBottomOverlay(
            bookID: book.id, palette: readerPalette, hasAttachedAudio: book.audiobookFileURL != nil,
            reservesExpandedDeck: reservesExpandedDeck,
            canShowFloating: !seated && iosChromeHidden && attachProgress == nil && audioIsThisBook,
            showSwitch: showSwitch, audioClearance: $readerAudioClearance, capsuleHeight: $readerCapsuleHeight,
            onExpand: toggleReaderChrome, onSwitch: activateThisBookAudio
        ) {
            if !book.isInLibrary {
                EmptyView()
            } else if seated {
                ScrollView {
                    VStack(spacing: 0) {
                        readerNotices
                        readerAudioFooter(canExpandRail: canExpandRail, compactPanel: false, alwaysVisible: true)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(readerPalette.paper)
            } else {
                VStack(spacing: 0) {
                    readerNotices
                    if !showSwitch || reservesExpandedDeck {
                        // Measure the same deck under both chrome states so
                        // showing the controls cannot change the pagination.
                        readerAudioFooter(canExpandRail: canExpandRail, compactPanel: compactPanel,
                                          alwaysVisible: reservesExpandedDeck)
                            .opacity(hideReservedDeck ? 0 : 1)
                            .readerAudioAccessibilityHidden(hideReservedDeck)
                            .allowsHitTesting(!hideReservedDeck)
                    }
                }
                .fixedSize(horizontal: false, vertical: reservesExpandedDeck)
                // Measure at the deck's full width before the asynchronous page reflow.
                // Use the live height so a growing deck also waits for enough room.
                .visualEffect { content, geometry in
                    content.opacity(!reservesExpandedDeck || geometry.size.height <= committedClearance ? 1 : 0)
                }
                .readerAudioAccessibilityHidden(!deckIsReady)
                .allowsHitTesting(deckIsReady)
                // Observe the size even while the deck is hidden for measurement.
                .onGeometryChange(for: CGFloat.self) { geometry in
                    measuresDeckHeight ? geometry.size.height.rounded(.up) : 0
                } action: { height in
                    readerExpandedDeckHeight = height
                }
            }
        }
    }

    @ViewBuilder
    private var readerNotices: some View {
        if let notice = syncBackupWorkingMessage ?? seekNotice {
            seekNoticeBanner(notice)
        }
        if alignmentRunning { alignmentBanner }
    }

    @ViewBuilder
    private func readerAudioFooter(canExpandRail: Bool, compactPanel: Bool, alwaysVisible: Bool = false) -> some View {
        if attachProgress != nil {
            attachAudiobookBar
        } else if showSwitchToAudioBar {
            switchToAudiobookBar(immersive: false)
        } else if let error = audioLoadErrorMessage {
            ReaderAudioLoadError(palette: readerPalette, message: error, onRetry: retryAudioLoad)
        } else if alwaysVisible || !iosChromeHidden {
            if book.audiobookFileURL != nil {
                ReaderAudioPanel(
                    bookID: book.id,
                    palette: readerPalette,
                    compact: compactPanel,
                    chapterTitle: currentSegment.map { displayChapterLabel(for: $0) },
                    chapterEndTime: currentChapterEndSeconds,
                    readAlongMode: $readAlongModeRaw,
                    hasAlignment: alignmentMap != nil,
                    onChapters: {
                        sidebarTab = .chapters
                        if canExpandRail { iosSidebarVisible = true }
                        else { iosShowChapterSheet = true }
                    },
                    canAlign: alignment.canBeginBookFileOperation(for: book.id) && !checkingAlignmentModel
                        && alignmentPrompt == nil,
                    onAlign: { runAlignment() },
                    onSentenceStep: denseWords.isEmpty ? nil : { seekToSentence(offset: $0) },
                    onBedside: audioIsThisBook && !readerRunsOnMac ? { bedsidePresentation = .manual } : nil
                )
            } else {
                attachAudiobookBar
            }
        }
    }

    private func switchToAudiobookBar(immersive: Bool) -> some View {
        ReaderSwitchToAudiobookBar(
            palette: readerPalette, loadedTitle: audio.loadedTitle, immersive: immersive,
            onSwitch: activateThisBookAudio
        )
    }
}

struct ReaderCommandLayout: Equatable {
    let adaptiveSinglePage: Bool
    let canExpandRail: Bool
}

/// Resolves the visible page's bookmark state inside its own body, so in
/// scroll mode only this view observes the visible paragraphs.
private struct ReaderBookmarkState<Content: View>: View {
    // A changed revision invalidates this view even in scroll mode.
    let annotationRevision: Int
    let resolvePage: () -> ReaderBookmarkPage?
    @ViewBuilder let button: (ReaderBookmarkPage?) -> Content

    var body: some View {
        // Observe visible scroll paragraphs only while evaluating this button.
        button(resolvePage())
    }
}

private struct ReaderBottomOverlay<Chrome: View>: View {
    @Environment(AudioCoordinator.self) private var audio

    let bookID: UUID
    let palette: ReaderPalette
    let hasAttachedAudio: Bool
    let reservesExpandedDeck: Bool
    let canShowFloating: Bool
    let showSwitch: Bool
    @Binding var audioClearance: CGFloat?
    @Binding var capsuleHeight: CGFloat?
    let onExpand: () -> Void
    let onSwitch: () -> Void
    @ViewBuilder let chrome: () -> Chrome

    var body: some View {
        let showFloating = canShowFloating && (audio.engine.state == .playing || audio.engine.state == .paused)
        ZStack(alignment: .bottom) {
            if hasAttachedAudio {
                // Both controls keep their intrinsic height even when hidden.
                // The taller one sets a single strip for this width and text size.
                ZStack(alignment: .bottom) {
                    ReaderFloatingAudioControls(
                        bookID: bookID, palette: palette, isVisible: showFloating, onExpand: onExpand
                    )
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.height.rounded(.up)
                    } action: { height in
                        capsuleHeight = height
                    }
                    ReaderSwitchToAudiobookBar(
                        palette: palette, loadedTitle: audio.loadedTitle, immersive: true, onSwitch: onSwitch
                    )
                    .opacity(showSwitch ? 1 : 0)
                    .readerAudioAccessibilityHidden(!showSwitch)
                    .allowsHitTesting(showSwitch)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.height.rounded(.up)
                } action: { height in
                    audioClearance = height
                }
            }
            // A reserved deck already separates its notices from the
            // floating strip, including while the deck itself is hidden.
            chrome()
                .padding(.bottom, !reservesExpandedDeck && (showSwitch || showFloating) ? (audioClearance ?? 0) : 0)
        }
    }
}

private struct ReaderViewport {
    let page: CGRect
    let rail: CGRect
    let title: CGRect
    let deck: CGRect
    let footer: CGRect
    let leaves: ReaderLeaves?
    let spine: ReaderLeaves?
    let singleLeaf: CGRect?
    let display: ReaderDisplayArea
    let seated: Bool
    let usesRail: Bool
    let railOnRight: Bool
    let canExpandRail: Bool
    let expanded: Bool
    // The spine can also temporarily reserve a leaf for a rail while a spread settles.
    let sidebarExpanded: Bool
    let compactPanel: Bool
    let outerLandscape: Bool
}

private extension View {
    func readerFrame(in rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height), alignment: alignment)
            .position(x: rect.midX, y: rect.midY)
    }

    func clippedReaderFrame(in rect: CGRect) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height))
            .clipped()
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct ReaderTypographyToolbarStyle: ButtonStyle {
    let palette: ReaderPalette
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(palette.accent)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
    }
}

struct ReaderCurlIdentity: Hashable {
    // The ReaderView bumps this when a new page geometry or page sequence commits.
    let revision: Int
    let useSpread: Bool
    let totalPages: Int
    let annotationRevision: Int
    let readAlongMode: String
    let hasAlignment: Bool
    let alignmentFileRevision: Int
    let paletteKey: String
}

struct ReaderCurlContentVersion: Equatable {
    let identity: ReaderCurlIdentity
    let leaves: ReaderLeaves?
    let singleLeaf: CGRect?
    let pairing: ReaderPagePairing
}

/// An assistive technology's scroll turns the page the way an edge tap
/// does, then says which page shows: left, up or next for the next page,
/// right, down or previous for the one before. Hosted tests call the
/// scroll; a real three-finger swipe is a device check.
@MainActor
struct ReaderPageScroll {
    let turn: (_ forward: Bool) -> Bool
    let announcement: () -> String
    var announce: (String) -> Void = { UIAccessibility.post(notification: .pageScrolled, argument: $0) }

    /// Looks up the turn when the scroll comes, not when the page is built.
    static func turning(
        by currentTurn: @escaping () -> ((Bool) -> Bool)?, announcement: @escaping () -> String
    ) -> ReaderPageScroll {
        ReaderPageScroll(turn: { currentTurn()?($0) ?? false }, announcement: announcement)
    }

    func scroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard let forward = Self.turnsForward(direction) else { return false }
        return scroll(forward: forward)
    }

    func scroll(forward: Bool) -> Bool {
        guard turn(forward) else { return false }
        // Read the place once the turn has moved it.
        DispatchQueue.main.async { announce(announcement()) }
        return true
    }

    nonisolated static func turnsForward(_ direction: UIAccessibilityScrollDirection) -> Bool? {
        switch direction {
        case .left, .up, .next: true
        case .right, .down, .previous: false
        @unknown default: nil
        }
    }
}

extension EnvironmentValues {
    /// The page's turn, for a paragraph that receives a page scroll.
    @Entry var readerPageScroll: ReaderPageScroll? = nil
}

/// The page container's scroll: without a turn (scrolling mode) it does nothing.
struct ReaderPageScrollAction: ViewModifier {
    let scroll: ReaderPageScroll?

    func body(content: Content) -> some View {
        content.accessibilityScrollAction { edge in
            _ = scroll?.scroll(forward: Self.turnsForward(edge))
        }
    }

    /// UIKit's left and next scrolls arrive as the leading edge, up as the top.
    static func turnsForward(_ edge: Edge) -> Bool {
        edge == .leading || edge == .top
    }
}

/// A margin beside a clipped spread that turns the page on a tap or a
/// sideways drag. It carries no accessibility modifier, which leaves no
/// element at all: hidden, SwiftUI still exposed an unlabelled element
/// there, and as a labelled button its frame stayed the whole page after a
/// rotation (its layout did not). Assistive technologies turn pages by the
/// page's scroll action.
struct ReaderSpreadTurnStrip: View {
    let forward: Bool
    let turn: (_ forward: Bool) -> Void

    /// VoiceOver and Switch Control turn pages by the page's scroll action.
    static func isOffered(in strip: CGRect, voiceOver: Bool, switchControl: Bool) -> Bool {
        !strip.isEmpty && !voiceOver && !switchControl
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { turn(forward) }
            .simultaneousGesture(DragGesture().onEnded { drag in
                let translation = drag.translation
                if abs(translation.width) > max(PageCurlReaderContainer.dragTurnDistance, abs(translation.height)) {
                    turn(translation.width < 0)
                }
            })
    }
}

extension View {
    @ViewBuilder
    func readerButtonStyle(ink: Color = Theme.ink) -> some View {
        #if targetEnvironment(macCatalyst)
        buttonStyle(ReaderHoverButtonStyle(ink: ink))
        #else
        buttonStyle(.plain)
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private struct ReaderHoverButtonStyle: ButtonStyle {
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ReaderHover(ink: ink, pressed: configuration.isPressed))
    }
}

private struct ReaderHover: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    let ink: Color
    let pressed: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if isEnabled && (hovering || pressed) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(ink.opacity(pressed ? 0.14 : 0.08))
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }
}
#endif

private struct ReaderOptionButtonStyle: ButtonStyle {
    let palette: ReaderPalette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? palette.ink : palette.muted)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 16)
            .background(configuration.isPressed ? palette.line : .clear)
            .contentShape(Rectangle())
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit
import InkAndEchoCore

extension ReaderView {
    var iosReaderLayout: some View {
        GeometryReader { geometry in
            let usesRail = readerUsesRail && geometry.size.width >= 520
            let canExpandRail = usesRail && geometry.size.width >= 700
            let railExpanded = canExpandRail && iosSidebarVisible && !iosChromeHidden
            let compactPanel = geometry.size.width >= 580
                && (readerRunsOnMac || geometry.size.height < 520)

            VStack(spacing: 0) {
                // The expanded rail reserves width before the page measures.
                // The remaining chrome stays independent of pagination.
                iosPageContent(allowSpread: readerRunsOnMac
                    || (readerUsesRail && geometry.size.width > geometry.size.height))
                    .padding(.leading, railExpanded ? readerRailWidth + 1 + readerSidebarWidth : 0)
                    .overlay(alignment: .leading) {
                        if usesRail && !iosChromeHidden {
                            readerRail(canExpand: canExpandRail, expanded: railExpanded)
                                .padding(.top, readerTitleBarHeight)
                        }
                    }
                    .overlay(alignment: .top) {
                        if !iosChromeHidden {
                            readerTitleBar(canExpandRail: canExpandRail)
                                .accessibilitySortPriority(1)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if readerUsesRail {
                            // Align with Aa, before Contents and Reader options.
                            typographyPopoverAnchor
                                .frame(width: readerToolbarButtonSize, height: readerToolbarButtonSize)
                                .padding(.trailing, readerTitleBarInset + 2 * readerToolbarButtonSize)
                                .padding(.top, (readerTitleBarHeight - readerToolbarButtonSize) / 2)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        readerBottomOverlay(canExpandRail: canExpandRail, compactPanel: compactPanel)
                    }
                ZStack {
                    Color.clear.frame(height: 44).allowsHitTesting(false)
                    readerProgressFooter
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
            readerContentsSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(readerPalette.paper)
                .presentationDragIndicator(.visible)
        }
    }

    private var readerRunsOnMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    private var readerUsesRail: Bool {
        readerRunsOnMac || UIDevice.current.userInterfaceIdiom == .pad
    }

    private var readerTitleBarHeight: CGFloat { 50 }
    private var readerTitleBarInset: CGFloat { 10 }
    private var readerToolbarButtonSize: CGFloat { 44 }
    private var readerRailWidth: CGFloat { 52 }
    private var readerSidebarWidth: CGFloat { readerRunsOnMac ? 224 : 252 }

    /// Measure the unpadded slot. UIKit's child views change size during
    /// a curl and must never drive repagination.
    private func iosPageContent(allowSpread: Bool) -> some View {
        GeometryReader { geometry in
            let slot = CGSize(width: geometry.size.width.rounded(.down), height: geometry.size.height.rounded(.down))
            pageSlot
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: ReaderSlot(size: slot, allowSpread: allowSpread, audioClearance: attachedAudioClearance)) {
                    #if targetEnvironment(macCatalyst)
                    if paginationRevision != 0 {
                        do { try await Task.sleep(for: .milliseconds(150)) }
                        catch { return }
                    }
                    #endif
                    guard !Task.isCancelled, slot.width > 1, slot.height > 1 else { return }
                    updateReaderGeometry(slot: slot, allowSpread: allowSpread)
                }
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
            return turnPage(for: press.key) ? .handled : .ignored
        }
        .onKeyPress(keys: [.escape]) { press in
            guard isUnmodifiedReaderKey(press) else { return .ignored }
            return handleReaderEscape() ? .handled : .ignored
        }
        #else
        .background { readerKeyboardShortcuts }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading page")
        .accessibilityAction(named: Text(iosChromeHidden ? "Show reader controls" : "Hide reader controls")) {
            toggleReaderChrome()
        }
        .accessibilityAction(.escape) {
            if !readerPresentationActive { toggleReaderChrome() }
        }
        .accessibilityAction(.magicTap) {
            if !readerPresentationActive && canToggleReaderPlayback { audio.toggleReaderPlayback() }
        }
    }

    @ViewBuilder
    private var pageSlot: some View {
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
            curlSurface
        } else if let segment = currentSegment, !paginated {
            scrollView(segment: segment)
        } else {
            Group {
                if currentSegment != nil {
                    ProgressView().tint(readerPalette.accent)
                } else {
                    Text("Empty chapter").foregroundStyle(readerPalette.muted)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { idlePaper }
        }
    }

    private var idlePaper: some View {
        readerPalette.paper.onTapGesture(perform: toggleReaderChrome)
    }

    private var curlSurface: some View {
        let identity = curlIdentity
        return PageCurlReaderContainer(
            totalPages: flatTotalPages,
            currentIndex: iosCurlBinding(identity: identity),
            useSpread: identity.useSpread,
            paperColor: UIColor(readerPalette.paper),
            pageBuilder: { iosBuildPage(at: $0, identity: identity) },
            fillerBuilder: { AnyView(readerPaper(at: $0, useSpread: identity.useSpread)) },
            flipController: $iosFlipController,
            animationsEnabled: animationsEnabled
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
                if mapping.segmentID != selectedSegmentID {
                    isRestoringProgress = true
                    selectedSegmentID = mapping.segmentID
                }
                currentPageIndex = mapping.pageIdx
            }
        )
    }

    private func iosBuildPage(at globalIndex: Int, identity: ReaderCurlIdentity) -> AnyView {
        let paper = readerPaper(at: globalIndex, useSpread: identity.useSpread)
        guard identity == curlIdentity,
              let mapping = flatSegmentAndPage(forGlobalIndex: globalIndex),
              let segment = readerDisplaySegment(for: mapping.segmentID)
        else { return AnyView(paper) }
        let pages = paginatedPages(for: segment)
        guard pages.indices.contains(mapping.pageIdx) else { return AnyView(paper) }

        return AnyView(
            pageSurface(segment: segment, page: pages[mapping.pageIdx], pageIndex: mapping.pageIdx)
                .background { paper }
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
                    toggleReaderChrome()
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

    private func turnPage(for key: KeyEquivalent) -> Bool {
        let forward: [KeyEquivalent] = [.rightArrow, .downArrow, .pageDown, .space]
        return iosFlipController?(forward.contains(key)) == true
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
    private var readerKeyboardShortcuts: some View {
        Group {
            ForEach(
                [KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow, .pageUp, .pageDown], id: \.character
            ) { key in
                Button("Turn page") { _ = turnPage(for: key) }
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
                else { _ = turnPage(for: .space) }
            }
            .keyboardShortcut(.space, modifiers: [])
            .buttonRepeatBehavior(.disabled)
            .disabled(readerPresentationActive || (!canToggleReaderPlayback && !paginated))
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
    #endif

    #if targetEnvironment(macCatalyst)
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

    private func readerTitleBar(canExpandRail: Bool) -> some View {
        HStack(spacing: 0) {
            readerIconButton("chevron.left", label: "Library") { iosDismiss() }
            Text(book.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(readerPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            typographyButton
                .buttonStyle(ReaderTypographyToolbarStyle(palette: readerPalette, size: readerToolbarButtonSize))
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
                            if book.audiobookFileURL != nil {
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
                    .frame(width: 280, height: min(readerOptionsHeight, 400))
                    .background(readerPalette.paper)
                    .presentationBackground(readerPalette.paper)
                    .presentationCompactAdaptation(.popover)
                    .readerAppearance(readerPalette)
                    .onDisappear {
                        let action = readerOptionAction
                        readerOptionAction = nil
                        if let action { Task { @MainActor in action() } }
                    }
                }
        }
        .padding(.horizontal, readerTitleBarInset)
        .frame(height: readerTitleBarHeight)
        .background(readerPalette.chrome)
        .background(readerPalette.paper)
        .overlay(alignment: .bottom) { readerChromeRule.frame(height: 1) }
    }

    private func readerRail(canExpand: Bool, expanded: Bool) -> some View {
        HStack(spacing: 0) {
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
            if expanded {
                readerChromeRule.frame(width: 1)
                sidebarTabContent()
                    .frame(width: readerSidebarWidth)
            }
        }
        .background(expanded ? Color.clear : readerPalette.chrome)
        .background(readerPalette.paper)
        .overlay(alignment: .trailing) { readerChromeRule.frame(width: 1) }
    }

    private func readerRailIcon(for tab: SidebarTab) -> String {
        switch tab {
        case .chapters: "list.bullet"
        case .bookmarks: "bookmark"
        case .notes: "text.bubble"
        }
    }

    private func readerIconButton(_ symbol: String, label: String, size: CGFloat = 44, action: @escaping () -> Void) -> some View {
        Button(action: action) { readerIcon(symbol, size: size) }
            .readerButtonStyle(ink: readerPalette.ink)
            .accessibilityLabel(label)
            .help(label)
    }

    private func readerIcon(_ symbol: String, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size < 44 ? 11 : 16, weight: .semibold))
            .foregroundStyle(readerPalette.accent)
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

    private func readerBottomOverlay(canExpandRail: Bool, compactPanel: Bool) -> some View {
        let showSwitch = iosChromeHidden && attachProgress == nil && showSwitchToAudioBar
        return ReaderBottomOverlay(
            bookID: book.id, palette: readerPalette, hasAttachedAudio: book.audiobookFileURL != nil,
            canShowFloating: iosChromeHidden && attachProgress == nil && audioIsThisBook,
            showSwitch: showSwitch, audioClearance: $readerAudioClearance,
            onExpand: toggleReaderChrome, onSwitch: activateThisBookAudio
        ) {
            VStack(spacing: 0) {
                readerNotices
                if !showSwitch {
                    readerAudioFooter(canExpandRail: canExpandRail, compactPanel: compactPanel)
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
    private func readerAudioFooter(canExpandRail: Bool, compactPanel: Bool) -> some View {
        if attachProgress != nil {
            attachAudiobookBar
        } else if showSwitchToAudioBar {
            switchToAudiobookBar(immersive: false)
        } else if let error = audioLoadErrorMessage {
            ReaderAudioLoadError(palette: readerPalette, message: error, onRetry: retryAudioLoad)
        } else if !iosChromeHidden {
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
                    onAlign: alignment.canBeginBookFileOperation(for: book.id) ? { runAlignment() } : nil,
                    onSentenceStep: denseWords.isEmpty ? nil : { seekToSentence(offset: $0) }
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

private struct ReaderBottomOverlay<Chrome: View>: View {
    @Environment(AudioCoordinator.self) private var audio

    let bookID: UUID
    let palette: ReaderPalette
    let hasAttachedAudio: Bool
    let canShowFloating: Bool
    let showSwitch: Bool
    @Binding var audioClearance: CGFloat?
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
                    ReaderSwitchToAudiobookBar(
                        palette: palette, loadedTitle: audio.loadedTitle, immersive: true, onSwitch: onSwitch
                    )
                    .opacity(showSwitch ? 1 : 0)
                    .allowsHitTesting(showSwitch)
                    .accessibilityHidden(!showSwitch)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.height.rounded(.up)
                } action: { height in
                    audioClearance = height
                }
            }
            chrome()
                .padding(.bottom, showSwitch || showFloating ? (audioClearance ?? 0) : 0)
        }
    }
}

private struct ReaderSlot: Equatable {
    let size: CGSize
    let allowSpread: Bool
    let audioClearance: CGFloat?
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

private struct ReaderCurlIdentity: Hashable {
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

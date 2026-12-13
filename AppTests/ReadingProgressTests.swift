import Foundation
import SwiftData
import SwiftUI
import UIKit
import XCTest
import InkAndEchoCore
@testable import InkAndEcho

@MainActor
final class ReadingProgressTests: XCTestCase {
    private let manual = ReaderDuoContinuity.Anchor(segmentID: "manual", word: 80)
    private let narrated = ReaderDuoContinuity.Anchor(segmentID: "narrated", word: 12)

    func testDuoCollapsedSlotLeavesPreviousPaginationCurrent() throws {
        var continuity = ReaderDuoContinuity()
        let innerWindow = CGSize(width: 669, height: 951)
        let inner = duoSlot(window: innerWindow, division: portraitDivision, spread: true)
        let first = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))

        // The window can include safe-area insets even when the page collapses.
        let collapsed = duoSlot(window: CGSize(width: 90, height: 120), size: CGSize(width: 0, height: 1))
        XCTAssertEqual(collapsed.display, .ordinary)
        XCTAssertNil(continuity.observe(collapsed, spread: false, didRestoreProgress: true))
        XCTAssertTrue(continuity.isCurrent(first))

        let emptyWindow = duoSlot(window: .zero, size: CGSize(width: 1, height: 1))
        XCTAssertEqual(emptyWindow.display, .ordinary)
        XCTAssertNil(continuity.observe(emptyWindow, spread: false, didRestoreProgress: true))
        XCTAssertTrue(continuity.isCurrent(first))

        let next = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))
        let position = continuity.resolvePosition(
            for: next, didRestoreProgress: true, reading: manual,
            narration: { XCTFail("A collapsed slot is not a fold"); return narrated }, pageIndex: { _ in 2 }
        )
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.placesPageOnRight, false)

        let outer = duoSlot(window: CGSize(width: 466, height: 678), audioClearance: nil, adaptiveSelected: true)
        XCTAssertEqual(outer.display, .possibleOuter)
        // A real outer observation counts before the clearance is ready to paginate.
        XCTAssertNotNil(continuity.observe(outer, spread: false, didRestoreProgress: true))
        let unfold = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))
        let unfoldedPosition = resolve(unfold, in: &continuity)
        XCTAssertEqual(unfoldedPosition?.anchor, narrated)
        XCTAssertEqual(unfoldedPosition?.placesPageOnRight, true)
    }

    func testAdaptivePagerUsesHingeBeforeFirstUnfoldAndExcludesOrdinaryCompactWindows() throws {
        var continuity = ReaderDuoContinuity()
        XCTAssertFalse(continuity.usesAdaptivePager)

        // Ordinary iPad Auto keeps the legacy native curl: a large window
        // without a division is ordinary, carries no continuity preferences,
        // and a possibleOuter candidate alone is not enough either.
        let ipad = duoSlot(window: CGSize(width: 1024, height: 1366),
                           adaptiveSelected: continuity.usesAdaptivePager)
        XCTAssertEqual(ipad.display, .ordinary)
        XCTAssertNil(ipad.duoPreferences)
        XCTAssertNotNil(continuity.observe(ipad, spread: false, didRestoreProgress: true))
        XCTAssertFalse(continuity.usesAdaptivePager)
        let compactWindow = CGSize(width: 466, height: 678)
        let ordinaryCompact = duoSlot(window: compactWindow, adaptiveSelected: continuity.usesAdaptivePager)
        XCTAssertEqual(ordinaryCompact.display, .possibleOuter)
        XCTAssertNil(ordinaryCompact.duoPreferences)
        XCTAssertFalse(ReaderView.adaptivePagerSelected(hasHinge: false, hasSeenDivision: false))

        let confirmedDuo = ReaderView.adaptivePagerSelected(hasHinge: true, hasSeenDivision: false)
        XCTAssertTrue(confirmedDuo)
        let outer = duoSlot(window: compactWindow, adaptiveSelected: confirmedDuo)
        XCTAssertEqual(outer.display, .possibleOuter)
        XCTAssertNotNil(outer.duoPreferences)
        XCTAssertNotNil(continuity.observe(outer, spread: false, didRestoreProgress: true))
        XCTAssertFalse(continuity.usesAdaptivePager)

        // The confirmed outer reader keeps the same route through an
        // intermediate frame where neither display can be identified.
        let transient = duoSlot(window: CGSize(width: 700, height: 900),
                                adaptiveSelected: confirmedDuo)
        XCTAssertEqual(transient.display, .ordinary)
        XCTAssertNotNil(transient.duoPreferences)
        XCTAssertNotNil(continuity.observe(transient, spread: false, didRestoreProgress: true))
        XCTAssertFalse(continuity.usesAdaptivePager)

        // The division is also sufficient evidence if its measurement
        // arrives before the hardware signal. Neither route loses the
        // narrated right-page placement.
        let inner = duoSlot(window: CGSize(width: 669, height: 951), division: portraitDivision,
                            spread: true, adaptiveSelected: continuity.usesAdaptivePager)
        XCTAssertEqual(inner.display, .inner)
        XCTAssertNotNil(inner.duoPreferences)
        let unfold = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))
        XCTAssertTrue(continuity.usesAdaptivePager)
        XCTAssertTrue(ReaderView.adaptivePagerSelected(hasHinge: false, hasSeenDivision: continuity.usesAdaptivePager))
        let unfolded = continuity.resolvePosition(
            for: unfold, didRestoreProgress: true, reading: manual,
            narration: { narrated }, pageIndex: { _ in 2 }
        )
        XCTAssertEqual(unfolded?.anchor, narrated)
        XCTAssertEqual(unfolded?.placesPageOnRight, true)

        // It stays selected through later outer and transient ordinary
        // measurements; once adaptive is confirmed those slots carry
        // preferences too.
        let outerAfter = duoSlot(window: CGSize(width: 466, height: 678),
                                 adaptiveSelected: continuity.usesAdaptivePager)
        XCTAssertNotNil(outerAfter.duoPreferences)
        XCTAssertNotNil(continuity.observe(outerAfter, spread: false, didRestoreProgress: true))
        XCTAssertTrue(continuity.usesAdaptivePager)
        let ipadAfter = duoSlot(window: CGSize(width: 1024, height: 1366),
                                adaptiveSelected: continuity.usesAdaptivePager)
        XCTAssertNotNil(ipadAfter.duoPreferences)
        XCTAssertNotNil(continuity.observe(ipadAfter, spread: false, didRestoreProgress: true))
        XCTAssertTrue(continuity.usesAdaptivePager)

        // A collapsed transient slot leaves the selection untouched.
        let collapsed = duoSlot(window: CGSize(width: 90, height: 120), size: CGSize(width: 0, height: 1))
        XCTAssertNil(continuity.observe(collapsed, spread: false, didRestoreProgress: true))
        XCTAssertTrue(continuity.usesAdaptivePager)

        // Older runtime (pre-27.1 without the DEBUG pose): the compact
        // candidate does not feed continuity early, so neither it nor the
        // first inner carries preferences and no unfold is invented; the
        // task-based pagination path stays in control.
        var older = ReaderDuoContinuity()
        let olderOuter = duoSlot(window: CGSize(width: 466, height: 678), candidateContinuity: false)
        XCTAssertNil(olderOuter.duoPreferences)
        XCTAssertNotNil(older.observe(olderOuter, spread: false, didRestoreProgress: true))
        let olderInner = duoSlot(window: CGSize(width: 669, height: 951), division: portraitDivision,
                                 spread: true, candidateContinuity: false)
        XCTAssertNil(olderInner.duoPreferences)
        let olderReflow = try XCTUnwrap(older.observe(olderInner, spread: true, didRestoreProgress: true))
        XCTAssertFalse(olderReflow.isUnfolding)
        let olderPosition = resolve(olderReflow, in: &older)
        XCTAssertEqual(olderPosition?.anchor, manual)
        XCTAssertEqual(olderPosition?.placesPageOnRight, false)
    }

    func testNativeCurlAnimationPolicyFoldsReduceMotionOnlyOniOS271() {
        // Ordinary iOS 27.1+ folds the system Reduce Motion into the setting.
        XCTAssertTrue(ReaderView.nativeCurlAnimations(
            userAnimations: true, reduceMotion: false, foldsReduceMotion: true))
        XCTAssertFalse(ReaderView.nativeCurlAnimations(
            userAnimations: true, reduceMotion: true, foldsReduceMotion: true))
        XCTAssertFalse(ReaderView.nativeCurlAnimations(
            userAnimations: false, reduceMotion: false, foldsReduceMotion: true))
        // The older iOS and Catalyst routes keep the plain user setting.
        XCTAssertTrue(ReaderView.nativeCurlAnimations(
            userAnimations: true, reduceMotion: true, foldsReduceMotion: false))
        XCTAssertTrue(ReaderView.nativeCurlAnimations(
            userAnimations: true, reduceMotion: false, foldsReduceMotion: false))
        XCTAssertFalse(ReaderView.nativeCurlAnimations(
            userAnimations: false, reduceMotion: true, foldsReduceMotion: false))
    }

    func testDuoSidebarRequestBlocksRightPageOnlyWhenTheRailExpands() throws {
        let options = ReaderDuoContinuity.Preferences(
            configuration: "body", twoPages: .always, paginated: true, sidebarRequested: true
        )
        let outer = duoSlot(window: CGSize(width: 466, height: 678), preferences: options)
        let portrait = duoSlot(window: CGSize(width: 669, height: 951), division: portraitDivision,
                              spread: true, preferences: options)
        let landscapeDivision = ReaderDivision(
            frame: CGRect(x: 0, y: 300, width: 951, height: 0), isActive: false
        )
        let expanded = duoSlot(window: CGSize(width: 951, height: 669), division: landscapeDivision,
                               spread: true, preferences: options)
        XCTAssertFalse(outer.sidebarExpanded)
        XCTAssertFalse(portrait.sidebarExpanded)
        XCTAssertTrue(expanded.sidebarExpanded)

        for inner in [portrait, expanded] {
            var continuity = ReaderDuoContinuity()
            _ = continuity.observe(outer, spread: false, didRestoreProgress: true)
            let unfold = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))
            let position = resolve(unfold, in: &continuity)
            XCTAssertEqual(position?.anchor, narrated)
            XCTAssertEqual(position?.placesPageOnRight, !inner.sidebarExpanded)
        }

        var continuity = ReaderDuoContinuity()
        let seated = duoSlot(
            window: CGSize(width: 951, height: 669),
            division: ReaderDivision(frame: CGRect(x: 0, y: 288, width: 951, height: 24)), preferences: options
        )
        XCTAssertFalse(seated.sidebarExpanded)
        let now = ContinuousClock.now
        _ = continuity.observe(outer, spread: false, didRestoreProgress: true, now: now)
        let single = try XCTUnwrap(continuity.observe(seated, spread: false, didRestoreProgress: true, now: now))
        XCTAssertEqual(resolve(single, in: &continuity)?.anchor, narrated)
        let spread = try XCTUnwrap(continuity.observe(portrait, spread: true, didRestoreProgress: true, now: now))
        XCTAssertEqual(resolve(spread, in: &continuity)?.placesPageOnRight, true)
    }

    private var portraitDivision: ReaderDivision {
        ReaderDivision(frame: CGRect(x: 0, y: 475, width: 669, height: 0), isActive: false)
    }

    /// The continuity preferences the production slot carries for a
    /// candidate or inner display when no explicit preferences are injected.
    private static let duoPreferences = ReaderDuoContinuity.Preferences(
        configuration: "body", twoPages: .always, paginated: true, sidebarRequested: false
    )

    /// Builds a slot the way the reader delivers it: preferences ride only
    /// when the production decision says so, derived from the live pager
    /// selection and the runtime candidate-continuity gate instead of
    /// injected unconditionally.
    private func duoSlot(
        window: CGSize, size: CGSize? = nil, division: ReaderDivision? = nil,
        spread: Bool = false, audioClearance: CGFloat? = 80,
        preferences: ReaderDuoContinuity.Preferences? = nil,
        adaptiveSelected: Bool = false, candidateContinuity: Bool = true
    ) -> ReaderSlot {
        let hasSpine = division?.axis == .vertical
        let seated = division?.axis == .horizontal && division?.isActive == true
        let pageSize = size ?? CGSize(width: window.width, height: window.height - 44)
        let display = ReaderDisplayArea(division: division, window: window, pageSize: pageSize)
        let resolved = preferences ?? (ReaderView.slotCarriesDuoPreferences(
            adaptiveSelected: adaptiveSelected, display: display,
            candidateContinuity: candidateContinuity) ? Self.duoPreferences : nil)
        let rail = ReaderRailLayout(width: window.width, seated: seated, prefersRail: true,
                                   hasSpine: hasSpine, sidebarRequested: resolved?.sidebarRequested ?? false)
        return ReaderSlot(
            size: pageSize, leafWidth: spread ? 320 : nil, audioClearance: audioClearance,
            display: display, duoPreferences: resolved, sidebarExpanded: rail.expanded
        )
    }

    func testDuoUnfoldDuringInitialRestoreLeavesSavedPositionInControl() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.possibleOuter, in: &continuity, restored: false)
        let first = try observe(.inner, in: &continuity, spread: true, restored: false)
        XCTAssertNil(continuity.resolvePosition(
            for: first, didRestoreProgress: false, reading: manual,
            narration: { XCTFail("Initial layout must restore saved progress"); return nil },
            pageIndex: { _ in 2 }
        ))

        let reflow = try observe(.inner, in: &continuity, spread: true)
        let position = resolve(reflow, in: &continuity)
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.placesPageOnRight, false)
    }

    func testDuoUnresolvedUnfoldCannotChangeTheNextReflow() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.possibleOuter, in: &continuity)
        let unfold = try observe(.inner, in: &continuity, spread: true)
        XCTAssertNil(continuity.resolvePosition(
            for: unfold, didRestoreProgress: true, reading: nil, narration: { narrated },
            pageIndex: { _ in nil }
        ))

        let reflow = try observe(.inner, in: &continuity, spread: true)
        let position = resolve(reflow, in: &continuity)
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.placesPageOnRight, false)
    }

    func testDuoMissingNarratedPageFallsBackToTheManualAnchor() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.possibleOuter, in: &continuity)
        let unfold = try observe(.inner, in: &continuity, spread: true)
        let position = continuity.resolvePosition(
            for: unfold, didRestoreProgress: true, reading: manual, narration: { narrated },
            pageIndex: { $0 == self.manual ? 2 : nil }
        )
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.page, 2)
        XCTAssertEqual(position?.placesPageOnRight, true)
    }

    func testDuoUnfoldKeepsThePageOnTheRightWhenTheRailIsOnTheRight() throws {
        let bounds = CGRect(x: 0, y: 0, width: 871, height: 591)
        let crease = ReaderDivision(frame: CGRect(x: 375, y: 0, width: 39, height: bounds.height))
        let leaves = try XCTUnwrap(crease.split(bounds))
        let spread = try XCTUnwrap(crease.spread(in: bounds, minimumGutter: 18, railWidth: 52))
        XCTAssertTrue(spread.railOnRight)
        let panes = ReaderRailLayout.duoPanes(
            left: leaves.first, right: leaves.second, railOnRight: spread.railOnRight, creaseIsActive: crease.isActive
        )
        XCTAssertEqual(panes.reading, leaves.first)
        let pendingPage = try XCTUnwrap(panes.pendingSpread)

        var continuity = ReaderDuoContinuity()
        let outer = duoSlot(window: CGSize(width: 466, height: 678), adaptiveSelected: true)
        _ = continuity.observe(outer, spread: false, didRestoreProgress: true)
        let inner = duoSlot(window: CGSize(width: 951, height: 669), size: bounds.size, division: crease, spread: true)
        let unfold = try XCTUnwrap(continuity.observe(inner, spread: true, didRestoreProgress: true))
        let position = try XCTUnwrap(resolve(unfold, in: &continuity))
        XCTAssertTrue(position.placesPageOnRight)
        XCTAssertEqual(pendingPage.minX, spread.right.minX)
    }

    func testDuoRapidSlotsInvalidateOldPaginationAndPlaceTheUnfoldedAnchor() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.inner, in: &continuity, spread: true)
        let outer = try observe(.possibleOuter, in: &continuity)
        XCTAssertEqual(resolve(outer, in: &continuity)?.anchor, manual)
        let oldUnfold = try observe(.inner, in: &continuity, spread: true)

        // These slots are delivered even though their pagination never commits.
        let transientOuter = try observe(.possibleOuter, in: &continuity)
        _ = try observe(.ordinary, in: &continuity)
        let single = try observe(.inner, in: &continuity)
        XCTAssertNil(resolve(oldUnfold, in: &continuity))
        XCTAssertNil(resolve(transientOuter, in: &continuity))
        let singlePosition = resolve(single, in: &continuity)
        XCTAssertEqual(singlePosition?.anchor, narrated)
        XCTAssertEqual(singlePosition?.placesPageOnRight, false)

        let spread = try observe(.inner, in: &continuity, spread: true)
        let spreadPosition = continuity.resolvePosition(
            for: spread, didRestoreProgress: true, reading: singlePosition?.anchor,
            narration: { XCTFail("The single-page reflow already followed narration"); return nil },
            pageIndex: { _ in 4 }
        )
        XCTAssertEqual(spreadPosition?.anchor, narrated)
        XCTAssertEqual(spreadPosition?.page, 4)
        XCTAssertEqual(spreadPosition?.placesPageOnRight, true)

        let later = try observe(.inner, in: &continuity, spread: true)
        XCTAssertEqual(resolve(later, in: &continuity)?.placesPageOnRight, false)
    }

    func testFoldingKeepsTheDisplayedManualAnchorWithoutSamplingNarration() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.inner, in: &continuity, spread: true)
        let outer = try observe(.possibleOuter, in: &continuity)
        let position = continuity.resolvePosition(
            for: outer, didRestoreProgress: true, reading: manual,
            narration: { XCTFail("Folding must preserve the displayed word"); return self.narrated },
            pageIndex: { $0 == self.manual ? 3 : nil }
        )
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.page, 3)
        XCTAssertEqual(position?.placesPageOnRight, false)
    }

    func testDuoNavigationWhileSinglePageCancelsDeferredRightPagePlacement() throws {
        var continuity = ReaderDuoContinuity()
        _ = try observe(.possibleOuter, in: &continuity)
        let single = try observe(.inner, in: &continuity)
        XCTAssertEqual(resolve(single, in: &continuity)?.anchor, narrated)

        let spread = try observe(.inner, in: &continuity, spread: true)
        // A page turn, chapter jump or scroll can arrive during replacement pagination.
        continuity.cancelUnfold()
        let position = resolve(spread, in: &continuity)
        XCTAssertEqual(position?.anchor, manual)
        XCTAssertEqual(position?.placesPageOnRight, false)
    }

    func testDuoDeferredPlacementExpiresAfterSinglePageSettles() throws {
        var continuity = ReaderDuoContinuity()
        let opened = ContinuousClock.now
        _ = try observe(.possibleOuter, in: &continuity, now: opened)
        let single = try observe(.inner, in: &continuity, now: opened)
        XCTAssertEqual(resolve(single, in: &continuity)?.anchor, narrated)

        let spread = try observe(.inner, in: &continuity, spread: true, now: opened.advanced(by: .seconds(2)))
        XCTAssertEqual(resolve(spread, in: &continuity)?.placesPageOnRight, false)
    }

    func testDuoDeferredPlacementCannotCarryAcrossReaderSettings() throws {
        let options: [ReaderDuoContinuity.Preferences] = [
            .init(configuration: "larger font", twoPages: .auto, paginated: true, sidebarRequested: false),
            .init(configuration: "body", twoPages: .auto, paginated: true, sidebarRequested: true)
        ]
        let opened = ContinuousClock.now
        for preference in options {
            var continuity = ReaderDuoContinuity()
            _ = try observe(.possibleOuter, in: &continuity, now: opened)
            let single = try observe(.inner, in: &continuity, now: opened)
            XCTAssertEqual(resolve(single, in: &continuity)?.anchor, narrated)

            let spread = try observe(.inner, in: &continuity, spread: true, preferences: preference, now: opened)
            let position = resolve(spread, in: &continuity)
            XCTAssertEqual(position?.anchor, manual)
            XCTAssertEqual(position?.placesPageOnRight, false)
        }
    }

    func testDuoDisallowingPreferenceSettlesUnfoldThroughLaterReflow() throws {
        let options: [ReaderDuoContinuity.Preferences] = [
            .init(configuration: "body", twoPages: .never, paginated: true, sidebarRequested: false),
            .init(configuration: "body", twoPages: .always, paginated: false, sidebarRequested: false)
        ]
        let now = ContinuousClock.now
        for preference in options {
            var continuity = ReaderDuoContinuity()
            _ = try observe(.possibleOuter, in: &continuity, preferences: preference, now: now)
            let single = try observe(.inner, in: &continuity, preferences: preference, now: now)
            let position = resolve(single, in: &continuity)
            XCTAssertEqual(position?.anchor, narrated)
            XCTAssertEqual(position?.placesPageOnRight, false)

            let next = try observe(.inner, in: &continuity, preferences: preference, now: now)
            XCTAssertFalse(next.isUnfolding)
        }
    }

    private func observe(
        _ display: ReaderDisplayArea, in continuity: inout ReaderDuoContinuity, spread: Bool = false,
        restored: Bool = true,
        preferences: ReaderDuoContinuity.Preferences = .init(
            configuration: "body", twoPages: .auto, paginated: true, sidebarRequested: false
        ),
        now: ContinuousClock.Instant = .now
    ) throws -> ReaderDuoContinuity.Reflow {
        let slot = ReaderSlot(
            size: CGSize(width: spread ? 950 : 466, height: 640), leafWidth: spread ? 460 : nil,
            audioClearance: 80, display: display, duoPreferences: preferences, sidebarExpanded: false
        )
        return try XCTUnwrap(continuity.observe(slot, spread: spread, didRestoreProgress: restored, now: now))
    }

    private func resolve(
        _ reflow: ReaderDuoContinuity.Reflow, in continuity: inout ReaderDuoContinuity
    ) -> ReaderDuoContinuity.Position? {
        continuity.resolvePosition(
            for: reflow, didRestoreProgress: true, reading: manual, narration: { narrated }, pageIndex: { _ in 2 }
        )
    }

    func testBackupImportsAndExportsPlaceAcrossBothFixtureSources() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let store = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"))
        let container = try ModelContainer(for: schema, configurations: [store])
        let context = container.mainContext
        let ebook = directory.appendingPathComponent("book.epub")
        let audio = directory.appendingPathComponent("audiobook.m4b")
        try Data().write(to: ebook)
        try Data("fixture audio".utf8).write(to: audio)
        let book = Book(title: "Fixture", author: "Tester", ebookFileURL: ebook, audiobookFileURL: audio)
        context.insert(book)
        try context.save()
        let input = AlignmentInput(segments: [
            TextSegment(id: "chapter-1", text: "Call me Ishmael."),
            TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
        ])
        let service = AlignmentService(modelContext: context)
        let apple = try backupURL("sync-backup-progress")
        let android = try backupURL("sync-backup-progress-android")
        let old = try backupURL("sync-backup")

        // Opening to the first page updates library recency, so it is newer
        // than either fixture even though this reader has never moved.
        let placeholder = ReadingProgress(book: book)
        context.insert(placeholder)
        book.progress = placeholder
        placeholder.recordReadingPosition(
            segmentID: "chapter-1", page: 0, word: 0, visibleBookWord: 0,
            wordCount: 6, opening: true, at: Date(timeIntervalSince1970: 1_820_000_000)
        )
        XCTAssertNil(placeholder.savedPositionDate)
        XCTAssertEqual(placeholder.readingPercent, 0)
        try context.save()

        let alignment = AlignmentCoordinator(store: nil)
        let first = try await service.importSyncBackup(from: apple, for: book, input: input, alignment: alignment)
        let applePlace = try XCTUnwrap(first.publishedSync?.place)
        XCTAssertEqual(first.progress, .unchanged)
        XCTAssertEqual(placeholder.firstWordIndex, 0)
        let firstCommit = Date(timeIntervalSince1970: 1_900_000_001.125)
        XCTAssertEqual(
            service.commitBackupPlace(applePlace, to: book, now: firstCommit), .applied(applePlace, audioSeconds: nil)
        )
        XCTAssertNil(book.progress?.savedAudioSeconds)
        XCTAssertEqual(book.progress?.currentCFI, "chapter-1")
        XCTAssertEqual(book.progress?.firstWordIndex, 2)
        XCTAssertEqual(book.progress?.readingPercent, 33)
        let firstExport = try await SyncBackupExporter.data(for: book, input: input)
        XCTAssertEqual(try SyncBackup.decode(firstExport).progress, SyncBackup.Progress(
            wordIndex: 2, audioSeconds: nil, percent: 33, updatedAt: firstCommit
        ))

        let second = try await service.importSyncBackup(from: android, for: book, input: input, alignment: alignment)
        let androidPlace = try XCTUnwrap(second.publishedSync?.place)
        XCTAssertNotEqual(first.publishedSync?.revision, second.publishedSync?.revision)
        XCTAssertEqual(second.publishedSync?.revision, alignment.fileChangeRevision(for: book.id))
        XCTAssertEqual(placeholder.firstWordIndex, 2)
        let secondCommit = Date(timeIntervalSince1970: 1_900_000_002.250)
        XCTAssertEqual(
            service.commitBackupPlace(androidPlace, to: book, now: secondCommit), .applied(androidPlace, audioSeconds: 2.25)
        )
        XCTAssertEqual(book.progress?.savedAudioSeconds, 2.25)
        XCTAssertEqual(book.progress?.currentCFI, "appendix-🌿")
        XCTAssertEqual(book.progress?.firstWordIndex, 1)
        XCTAssertEqual(book.progress?.bookWordIndex, 4)
        XCTAssertEqual(book.progress?.readingPercent, 66)
        XCTAssertEqual(book.progress?.positionUpdatedAt, secondCommit)

        let withoutProgress = try await service.importSyncBackup(from: old, for: book, input: input, alignment: alignment)
        XCTAssertNil(withoutProgress.publishedSync?.place)
        let remapped = AlignmentInput(segments: [TextSegment(id: "different", text: "Call me Ishmael."), input.segments[1]])
        let mismatched = try await service.importSyncBackup(from: android, for: book, input: remapped, alignment: alignment)
        XCTAssertNotNil(mismatched.publishedSync)
        XCTAssertNil(mismatched.publishedSync?.place)

        // A reflow puts the same local word on a page starting one word earlier.
        placeholder.recordReadingPosition(
            segmentID: "appendix-🌿", page: 0, word: 1, visibleBookWord: 3, wordCount: 6, opening: false
        )
        try context.save()
        let reflowed = try await SyncBackupExporter.data(for: book, input: input)
        let reflowedPlace = try XCTUnwrap(SyncBackup.decode(reflowed).progress)
        XCTAssertEqual(reflowedPlace.wordIndex, 3)
        XCTAssertEqual(reflowedPlace.percent, 50)
        XCTAssertEqual(reflowedPlace.updatedAt, secondCommit)
        XCTAssertEqual(placeholder.firstWordIndex, 1)

        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<ReadingProgress>()).count, 1)
    }

    func testAudioStartsAtSavedWordAndFirstCheckpointKeepsTheTextPlace() throws {
        try withWordResumeFixture { book, row, map, player in
            book.alignmentMapURL = map
            row.lastReadAt = .distantPast
            XCTAssertTrue(player.present(book: book, backgroundMode: false))
            XCTAssertEqual(player.engine.currentTime, 25, "word 9 uses the preceding aligned word 7 without a rewind")
            XCTAssertNil(row.savedAudioSeconds, "loading alone does not record playback")
            try player.engine.play()
            XCTAssertEqual(row.savedAudioSeconds, 25)
            XCTAssertEqual(row.currentCFI, "two")
            XCTAssertEqual(row.firstWordIndex, 9)
            XCTAssertEqual(row.bookWordIndex, 49)
        }
    }

    func testWordResumeRequiresNoSavedAudioAndAnEarlierTimeInThisChapter() throws {
        try withWordResumeFixture { book, row, map, player in
            book.alignmentMapURL = map
            @MainActor func check(_ segment: String, _ word: Int, _ global: Int, _ expected: Double) {
                row.currentCFI = segment
                row.firstWordIndex = word
                row.bookWordIndex = global
                XCTAssertTrue(player.switchTo(book: book))
                XCTAssertEqual(player.engine.currentTime, expected, "\(segment) word \(word)")
                player.unload()
            }
            check("one", 0, 0, 0)
            check("two", 1, 41, 0)
            check("missing", 9, 49, 0)
            check("two", 7, 47, 25)
            row.audioPositionRecorded = true
            check("two", 7, 47, 0)
            row.currentAudioSeconds = 12
            check("two", 7, 47, 12)
            row.audioPositionRecorded = false
            check("two", 7, 47, 25)
        }
    }

    func testWordResumeWaitsForCoveragePastTheAlignmentFrontier() throws {
        for supplied in [true, false] {
            try withWordResumeFixture { book, row, file, player in
                let full = try Data(contentsOf: file)
                let partial = AlignmentMap(words: [
                    .init(segmentId: "two", wordIndex: 7, startSeconds: 22, endSeconds: 23, confidence: 1)
                ], sentences: [], wordTimes: [
                    .init(segmentId: "two", wordIndices: [3, 7], starts: [20, 22])
                ], createdAt: .now, modelIdentifier: "fixture")
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(partial).write(to: file)
                book.alignmentMapURL = file

                XCTAssertTrue(player.present(book: book, backgroundMode: false, map: supplied ? partial : nil))
                XCTAssertEqual(player.engine.currentTime, 0, "word 9 is past the last aligned word 7")
                XCTAssertNil(row.savedAudioSeconds)
                if supplied {
                    try player.engine.play()
                    XCTAssertEqual(player.engine.currentTime, 0)
                    XCTAssertNil(row.savedAudioSeconds, "the automatic start is not a recorded seek to zero")
                    player.unload()
                }
                try full.write(to: file)
                if supplied { XCTAssertTrue(player.switchTo(book: book)) }
                try player.engine.play()
                XCTAssertEqual(row.savedAudioSeconds, 25, "the finished map now spans word 9")
            }
        }
    }

    func testLegacyChapterStartWaitsForAlignmentBeforeSavingZero() throws {
        let first = SegmentWordTimes(segmentId: "one", wordIndices: [0], starts: [1])
        let second = SegmentWordTimes(segmentId: "two", wordIndices: [0], starts: [20])
        for (chapter, partial) in [("two", false), ("two", true), ("one", true)] {
            try withWordResumeFixture { book, row, file, player in
                row.currentCFI = chapter
                row.firstWordIndex = 0
                row.bookWordIndex = nil
                row.bookWordCount = nil
                func writeMap(_ times: [SegmentWordTimes]) throws {
                    let map = AlignmentMap(words: [], sentences: [], wordTimes: times,
                                           createdAt: .now, modelIdentifier: "fixture")
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    try encoder.encode(map).write(to: file)
                    book.alignmentMapURL = file
                }

                if partial { try writeMap([first]) }
                XCTAssertTrue(player.switchTo(book: book))
                try player.engine.play()
                XCTAssertEqual(player.engine.currentTime, 0)
                if chapter == "one" {
                    XCTAssertEqual(row.savedAudioSeconds, 0, "the map confirms this is the start of the book")
                    return
                }
                XCTAssertNil(row.savedAudioSeconds)
                player.unload()

                try writeMap([first, second])
                XCTAssertTrue(player.switchTo(book: book))
                try player.engine.play()
                XCTAssertEqual(row.savedAudioSeconds, 20, "resume the first word of the later chapter")
            }
        }
    }

    func testAttachedAudioPicksUpALateMapBeforeFirstPlay() throws {
        for reopen in [false, true] {
            try withWordResumeFixture { book, row, map, player in
                XCTAssertTrue(player.switchTo(book: book, resume: false))
                XCTAssertEqual(player.engine.currentTime, 0)
                XCTAssertNil(row.savedAudioSeconds)
                book.alignmentMapURL = map
                if reopen {
                    XCTAssertTrue(player.present(book: book, backgroundMode: false))
                    XCTAssertEqual(player.engine.currentTime, 25)
                }
                try player.engine.play()
                XCTAssertEqual(player.engine.currentTime, 25)
                XCTAssertEqual(row.savedAudioSeconds, 25)
                XCTAssertEqual(row.bookWordIndex, 49)
            }
        }
        try withWordResumeFixture { book, row, map, player in
            XCTAssertTrue(player.switchTo(book: book, resume: false))
            player.engine.seek(to: 0)
            XCTAssertEqual(row.savedAudioSeconds, 0)
            book.alignmentMapURL = map
            try player.engine.play()
            XCTAssertEqual(player.engine.currentTime, 0, "an explicit seek wins over late alignment")
        }
    }

    private func withWordResumeFixture(_ test: (Book, ReadingProgress, URL, AudioCoordinator) throws -> Void) throws {
        try withShortcutAudioFixture { book, defaults in
            let context = try XCTUnwrap(book.modelContext)
            let row = ReadingProgress(book: book, currentCFI: "two", firstWordIndex: 9)
            row.bookWordIndex = 49
            row.bookWordCount = 100
            context.insert(row)
            book.progress = row
            try context.save()
            let map = AlignmentMap(words: [], sentences: [], wordTimes: [
                .init(segmentId: "one", wordIndices: [0, 8], starts: [1, 10]),
                .init(segmentId: "two", wordIndices: [3, 7, 12], starts: [20, 25, 31])
            ], createdAt: .now, modelIdentifier: "fixture")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(map).write(to: file)
            let player = AudioCoordinator(playbackDefaults: defaults)
            defer { player.unload() }
            try test(book, row, file, player)
        }
    }

    func testDirectAudioSwitchKeepsBothPlayheadsAndLoadsImportedTimeExactly() throws {
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let file = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "m4b"))
        let a = Book(title: "A", author: "Tester", audiobookFileURL: file)
        let b = Book(title: "B", author: "Tester", audiobookFileURL: file)
        context.insert(a)
        context.insert(b)
        let imported = ReadingProgress(book: b, currentAudioSeconds: 25, lastReadAt: .distantPast)
        imported.audioPositionRecorded = true
        imported.audioPositionIsImported = true
        context.insert(imported)
        b.progress = imported
        try context.save()

        let coordinator = AudioCoordinator()
        defer { coordinator.unload() }
        XCTAssertTrue(coordinator.switchTo(book: a))
        coordinator.engine.seek(to: 12.5)
        XCTAssertTrue(coordinator.switchTo(book: b, smartRewind: true))
        XCTAssertEqual(coordinator.engine.currentTime, 25)
        XCTAssertEqual(a.progress?.savedAudioSeconds, 12.5)
        coordinator.engine.seek(to: 31)
        XCTAssertTrue(coordinator.switchTo(book: a))
        XCTAssertEqual(coordinator.engine.currentTime, 12.5)
        XCTAssertEqual(b.progress?.savedAudioSeconds, 31)
        XCTAssertEqual(b.progress?.audioPositionIsImported, false)
    }

    func testRetainedReaderRedrawsAndDisappearsAfterRemoval() async throws {
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let book = Book(title: "Fixture", author: "Tester")
        container.mainContext.insert(book)
        try container.mainContext.save()
        let id = book.id
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = AudioCoordinator(playbackDefaults: defaults)
        let alignment = AlignmentCoordinator(store: nil)
        let reader = ReaderView(book: book, audio: audio, libraryAudioRequest: .constant(nil), alignment: alignment)
        let host = UIHostingController(rootView: reader.environment(audio).modelContainer(container)
            .defaultAppStorage(defaults))
        host.safeAreaRegions = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        await nextMainQueueTurn()
        XCTAssertGreaterThan(host.sizeThatFits(in: window.bounds.size).height, 0)

        // The library posts this revision after saving the deletion. The
        // outgoing destination can still redraw and run its cleanup.
        try ImportService(modelContext: container.mainContext).deleteBook(book)
        alignment.alignmentFileChanged(for: id)
        await nextMainQueueTurn()
        window.layoutIfNeeded()
        XCTAssertEqual(host.sizeThatFits(in: window.bounds.size).height, 0)
    }

    func testRetainedReaderIgnoresAlignmentAndAudioCallbacksAfterRemoval() throws {
        try withShortcutAudioFixture { book, defaults in
            let context = try XCTUnwrap(book.modelContext)
            let audio = AudioCoordinator(playbackDefaults: defaults)
            let alignment = AlignmentCoordinator(store: nil)
            let reader = ReaderView(book: book, audio: audio, libraryAudioRequest: .constant(nil), alignment: alignment)
            XCTAssertTrue(audio.switchTo(book: book))
            defer { audio.unload() }
            // Keep the matching job visible for this synchronous callback,
            // cancelling before the alignment task gets to run.
            alignment.start(book: book, modelContext: context, choice: .normal)
            defer { alignment.cancel() }
            XCTAssertTrue(reader.alignmentRunning)
            XCTAssertTrue(reader.audioIsThisBook)

            try ImportService(modelContext: context).deleteBook(book)
            XCTAssertFalse(reader.alignmentRunning)
            XCTAssertFalse(reader.audioIsThisBook)
        }
    }

    func testResumeShortcutContinuesPreviouslyPlayingBookAtSavedPosition() throws {
        for readerLoadsFirst in [false, true] {
            try withShortcutAudioFixture { book, defaults in
                do {
                    let previous = AudioCoordinator(playbackDefaults: defaults)
                    XCTAssertTrue(previous.switchTo(book: book))
                    previous.engine.seek(to: 25)
                    try previous.engine.play()
                }
                // The normal reader can start loading before perform() runs.
                // Age the checkpoint enough to detect an accidental rewind.
                let progress = try XCTUnwrap(book.progress)
                progress.lastReadAt = .distantPast
                let current = AudioCoordinator(playbackDefaults: defaults)
                defer { current.unload() }
                if readerLoadsFirst {
                    XCTAssertTrue(current.present(book: book, backgroundMode: false))
                    XCTAssertEqual(current.engine.state, .ready)
                    XCTAssertEqual(current.engine.currentTime, 25 - AudioEngine.smartRewindSeconds)
                }
                let router = ResumeCurrentBookRouter()
                router.request()
                var opened: Book?
                XCTAssertTrue(router.handleActiveScene(audio: current, lastBook: { book }, open: { opened = $0 }))
                XCTAssertEqual(opened?.id, book.id)
                XCTAssertFalse(router.isPending)
                XCTAssertTrue(current.isLoaded(book))
                XCTAssertEqual(current.engine.state, .playing)
                XCTAssertEqual(current.engine.currentTime, 25)

                current.engine.seek(to: 31)
                router.request()
                XCTAssertTrue(router.handleActiveScene(audio: current, lastBook: { book }, open: { opened = $0 }))
                XCTAssertEqual(current.engine.state, .playing)
                XCTAssertEqual(current.engine.currentTime, 31)
            }
        }
    }

    func testResumeShortcutLeavesPausedBookPausedAcrossRelaunch() throws {
        try withShortcutAudioFixture { book, defaults in
            do {
                let previous = AudioCoordinator(playbackDefaults: defaults)
                XCTAssertTrue(previous.switchTo(book: book))
                previous.engine.seek(to: 25)
                try previous.engine.play()
                previous.engine.pause()
                previous.resumePlaybackForShortcut(for: book)
                XCTAssertEqual(previous.engine.state, .paused)
            }

            let current = AudioCoordinator(playbackDefaults: defaults)
            defer { current.unload() }
            XCTAssertTrue(current.present(book: book, backgroundMode: false))
            current.resumePlaybackForShortcut(for: book)
            XCTAssertEqual(current.engine.state, .ready)
            XCTAssertEqual(current.engine.currentTime, book.progress?.savedAudioSeconds)
        }
    }

    func testOrdinaryLaunchDiscardsPlaybackBeforeALaterShortcutOpensTheBook() throws {
        try withShortcutAudioFixture { book, defaults in
            do {
                let previous = AudioCoordinator(playbackDefaults: defaults)
                XCTAssertTrue(previous.switchTo(book: book))
                previous.engine.seek(to: 25)
                try previous.engine.play()
            }
            let current = AudioCoordinator(playbackDefaults: defaults)
            defer { current.unload() }
            let router = ResumeCurrentBookRouter()
            XCTAssertFalse(router.handleActiveScene(audio: current, lastBook: { book }) { _ in
                XCTFail("No shortcut pending")
            })
            XCTAssertTrue(current.present(book: book, backgroundMode: false))
            XCTAssertEqual(current.engine.state, .ready)

            router.request()
            var opened: Book?
            XCTAssertTrue(router.handleActiveScene(audio: current, lastBook: { book }, open: { opened = $0 }))
            XCTAssertEqual(opened?.id, book.id)
            XCTAssertEqual(current.engine.state, .ready)
        }
    }

    func testResumeIntentLeavesItsRequestForTheActiveScene() async throws {
        let router = ResumeCurrentBookRouter.shared
        let audio = AudioCoordinator(playbackDefaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        defer { _ = router.handleActiveScene(audio: audio, lastBook: { nil }, open: { _ in }) }
        _ = try await ResumeCurrentBookIntent().perform()
        XCTAssertTrue(router.isPending)
        XCTAssertTrue(router.handleActiveScene(audio: audio, lastBook: { nil }) { _ in XCTFail("No saved book") })
        XCTAssertFalse(router.isPending)
    }

    func testLegacyPagerReplaysTheLatestJumpAfterCompletedAndCancelledGestures() async {
        for completed in [true, false] {
            var index = 0
            let pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
            let coordinator = pager.makeCoordinator()
            let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
            let firstPage = testPage(0)
            controller.setViewControllers([firstPage], direction: .forward, animated: false)
            let nextPage = testPage(1)
            coordinator.pageViewController(controller, willTransitionTo: [nextPage])
            index = 2
            coordinator.deferUpdate(pager)
            index = 4
            coordinator.deferUpdate(pager)
            if completed { controller.setViewControllers([nextPage], direction: .forward, animated: false) }
            coordinator.pageViewController(
                controller, didFinishAnimating: true, previousViewControllers: [firstPage],
                transitionCompleted: completed
            )
            await nextMainQueueTurn()
            XCTAssertEqual(index, 4)
            XCTAssertEqual((controller.viewControllers?.first as? IndexedHostingController)?.pageIndex, 4)
            XCTAssertNil(coordinator.pendingParent)
            XCTAssertFalse(coordinator.isUserTransitioning)
        }
    }

    func testProgrammaticPagerCompletionReleasesTurnAndReconcilesTheLatestJump() async {
        for finished in [true, false] {
            var index = 1
            var turnActivity: [Bool] = []
            var pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
            pager.turnActivityChanged = { turnActivity.append($0) }
            let coordinator = pager.makeCoordinator()
            let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
            controller.setViewControllers([testPage(1)], direction: .forward, animated: false)
            let completion = coordinator.beginProgrammaticTurn(on: controller)
            index = 3
            coordinator.deferUpdate(pager)
            XCTAssertTrue(coordinator.isProgrammaticTurnInFlight)
            completion(finished)
            await nextMainQueueTurn()
            XCTAssertEqual((controller.viewControllers?.first as? IndexedHostingController)?.pageIndex, 3)
            XCTAssertFalse(coordinator.isProgrammaticTurnInFlight)
            XCTAssertNil(coordinator.pendingParent)
            XCTAssertEqual(turnActivity, [true, false])
        }
    }

    func testSizeTransitionAppliesNewContentADroppedSetCarriedAtTheSameIndex() throws {
        var index = 2
        var pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
        pager.contentVersion = contentVersion(1)
        let coordinator = pager.makeCoordinator()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.sizeTransitionEnded(on: controller)
        let old = try XCTUnwrap(controller.viewControllers?.first as? IndexedHostingController)
        XCTAssertEqual(old.pageIndex, 2)
        // Mid-rotation, UIKit drops the set that carried a new pagination at
        // the same index. Its reconcile has already taken the new snapshot.
        var reflowed = pager
        reflowed.contentVersion = contentVersion(2)
        coordinator.parent = reflowed
        coordinator.sizeTransitionEnded(on: controller)
        let shown = try XCTUnwrap(controller.viewControllers?.first as? IndexedHostingController)
        XCTAssertFalse(shown === old, "The page built for the old layout stays")
        XCTAssertEqual(shown.pageIndex, 2)
        XCTAssertEqual(shown.content.version, contentVersion(2))
    }

    func testSizeTransitionReleasesAProgrammaticTurnWhoseSetUIKitDropped() async {
        var index = 1
        var turnActivity: [Bool] = []
        var pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
        pager.turnActivityChanged = { turnActivity.append($0) }
        let coordinator = pager.makeCoordinator()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        controller.setViewControllers([testPage(1)], direction: .forward, animated: false)
        // A turn to page 2 whose animated set UIKit dropped: no completion.
        index = 2
        let lateCompletion = coordinator.beginProgrammaticTurn(on: controller)
        index = 3
        coordinator.deferUpdate(pager)
        coordinator.sizeTransitionEnded(on: controller)
        XCTAssertFalse(coordinator.isProgrammaticTurnInFlight, "Every later update would wait for the turn")
        XCTAssertEqual((controller.viewControllers?.first as? IndexedHostingController)?.pageIndex, 3)
        XCTAssertNil(coordinator.pendingParent)
        XCTAssertEqual(turnActivity, [true, false])
        // A completion that comes after all changes nothing.
        lateCompletion(false)
        await nextMainQueueTurn()
        XCTAssertEqual(turnActivity, [true, false])

        // A set UIKit applied completes on its own: the turn stays.
        index = 4
        controller.setViewControllers([testPage(4)], direction: .forward, animated: false)
        let completion = coordinator.beginProgrammaticTurn(on: controller)
        coordinator.sizeTransitionEnded(on: controller)
        XCTAssertTrue(coordinator.isProgrammaticTurnInFlight)
        completion(true)
        await nextMainQueueTurn()
        XCTAssertFalse(coordinator.isProgrammaticTurnInFlight)
    }

    /// A curl past either end bounces off the fillers and leaves the place
    /// on whichever page of the spread it was: the left page, the right page
    /// (an unfold or a restore can put it there), or the first spread's.
    func testACurlPastAnEndKeepsThePlace() async {
        for (start, curl) in [(4, [6, 7]), (5, [6, 7]), (1, [-2, -1]), (0, [-2, -1])] {
            var index = start
            let pager = PageCurlReaderContainer(
                totalPages: 6, currentIndex: Binding(get: { index }, set: { index = $0 }), useSpread: true,
                paperColor: .white, pageBuilder: { _ in AnyView(Color.white) },
                fillerBuilder: { _ in AnyView(Color.white) }, flipController: .constant(nil)
            )
            let coordinator = pager.makeCoordinator()
            let controller = UIPageViewController(
                transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.mid.rawValue)]
            )
            controller.isDoubleSided = true
            let left = (start / 2) * 2
            let shown = [testPage(left), testPage(left + 1)]
            controller.setViewControllers(shown, direction: .forward, animated: false)
            let fillers = curl.map(testPage)
            coordinator.pageViewController(controller, willTransitionTo: fillers)
            controller.setViewControllers(fillers, direction: .forward, animated: false)
            coordinator.pageViewController(
                controller, didFinishAnimating: true, previousViewControllers: shown, transitionCompleted: true
            )
            await nextMainQueueTurn()
            XCTAssertEqual(index, start, "place on page \(start), curl onto \(curl)")
            XCTAssertEqual((controller.viewControllers?.first as? IndexedHostingController)?.pageIndex, left)
        }
    }

    func testSizeTransitionReleasesADroppedTurnWithNoUpdateWaiting() {
        var index = 1
        let pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
        let coordinator = pager.makeCoordinator()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        controller.setViewControllers([testPage(1)], direction: .forward, animated: false)
        // A turn to page 2 whose set UIKit dropped, with nothing deferred.
        index = 2
        _ = coordinator.beginProgrammaticTurn(on: controller)
        coordinator.sizeTransitionEnded(on: controller)
        XCTAssertFalse(coordinator.isProgrammaticTurnInFlight)
        XCTAssertEqual((controller.viewControllers?.first as? IndexedHostingController)?.pageIndex, 2)
        XCTAssertNil(coordinator.pendingParent)
    }

    func testSizeTransitionDuringAUserTurnKeepsTheNewerPendingUpdate() {
        var index = 2
        var pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
        pager.contentVersion = contentVersion(1)
        let coordinator = pager.makeCoordinator()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        controller.setViewControllers([testPage(2)], direction: .forward, animated: false)
        // A finger holds a half-turned page while the rotated layout arrives.
        coordinator.pageViewController(controller, willTransitionTo: [testPage(3)])
        var rotated = pager
        rotated.contentVersion = contentVersion(2)
        coordinator.deferUpdate(rotated)
        coordinator.sizeTransitionEnded(on: controller)
        XCTAssertEqual(coordinator.pendingParent?.contentVersion, contentVersion(2))
    }

    func testSizeTransitionEndingAfterDismantleChangesNothing() {
        var index = 3
        let pager = makeTestPager(index: Binding(get: { index }, set: { index = $0 }))
        let coordinator = pager.makeCoordinator()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        let page = testPage(1)
        controller.setViewControllers([page], direction: .forward, animated: false)
        PageCurlReaderContainer.dismantleUIViewController(controller, coordinator: coordinator)
        coordinator.sizeTransitionEnded(on: controller)
        XCTAssertTrue(controller.viewControllers?.first === page)
    }

    private func contentVersion(_ revision: Int) -> ReaderCurlContentVersion {
        ReaderCurlContentVersion(
            identity: ReaderCurlIdentity(
                revision: revision, useSpread: false, totalPages: 5, annotationRevision: 0, readAlongMode: "off",
                hasAlignment: false, alignmentFileRevision: 0, paletteKey: "paper"
            ),
            leaves: nil, singleLeaf: nil, pairing: ReaderPagePairing()
        )
    }

    private func makeTestPager(index: Binding<Int>) -> PageCurlReaderContainer {
        PageCurlReaderContainer(
            totalPages: 5, currentIndex: index, useSpread: false, paperColor: .white,
            pageBuilder: { _ in AnyView(Color.white) }, fillerBuilder: { _ in AnyView(Color.white) },
            flipController: .constant(nil)
        )
    }

    private func testPage(_ index: Int) -> IndexedHostingController {
        IndexedHostingController(pageIndex: index, rootView: AnyView(Color.white), paperColor: .white)
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func withShortcutAudioFixture(_ test: (Book, UserDefaults) throws -> Void) throws {
        let suite = "ResumeCurrentBookTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let audio = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "m4b"))
        let book = Book(title: "Fixture", author: "Tester", audiobookFileURL: audio)
        container.mainContext.insert(book)
        try container.mainContext.save()
        try test(book, defaults)
    }

    private func backupURL(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "inkecho-sync.json"))
    }
}

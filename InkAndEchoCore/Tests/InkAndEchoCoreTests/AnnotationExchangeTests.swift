import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Annotation exchange")
struct AnnotationExchangeTests {
    private let segments = [
        TextSegment(id: "chapter-1", text: "Call me Ishmael."),
        TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
    ]

    @Test func standaloneFixtureReadsAndWritesTheSameDocument() throws {
        let original = try fixture("annotations-shared")
        let contents = try AnnotationFile.read(original)
        #expect(contents.isSameBook(as: segments))
        #expect(contents.annotations.malformedCount == 0)
        #expect(contents.annotations.items.map(\.kind) == [.highlight, .note, .bookmark, .highlight])

        let encoded = try AnnotationFile(
            app: .init(platform: .ios, version: "0.2.2"), title: "Fixture", author: "Test Author",
            segments: segments, annotations: contents.annotations.items,
            exportedAt: try #require(WireDate.parse("2026-12-07T13:15:00Z"))
        ).encoded()
        #expect(try object(encoded) == object(original))
    }

    @Test func backupFixtureRoundTripsAndOnlyItsAnnotationsAreNeededHere() throws {
        let original = try fixture("sync-backup-annotations.inkecho-sync")
        let backup = try SyncBackup.decode(original)
        #expect(backup.annotations?.items.count == 4)
        #expect(try object(backup.encoded()) == object(original))
        #expect(try AnnotationFile.read(original).annotations == backup.annotations)
        #expect(AnnotationFile.fileName(for: "A/B: C?") == "A_B_ C_ annotations.json")
    }

    @Test(arguments: ["sync-backup.inkecho-sync", "sync-backup-progress.inkecho-sync", "sync-backup-android.inkecho-sync"])
    func olderBackupsStillDecodeWithoutAnnotations(name: String) throws {
        let backup = try SyncBackup.decode(fixture(name))
        #expect(backup.annotations == nil)
        #expect(try object(backup.encoded())["annotations"] == nil)
    }

    @Test func oneBadItemIsCountedAndNeverFailsTheBackup() throws {
        var json = try #require(
            try JSONSerialization.jsonObject(with: fixture("sync-backup-annotations.inkecho-sync")) as? [String: Any]
        )
        var items = try #require(json["annotations"] as? [Any])
        items[1] = ["id": "broken"]
        var halfRange = try #require(items[0] as? [String: Any])
        halfRange["quoteEnd"] = NSNull()
        items.append(halfRange)
        items.append("not an object")
        var lenient = try #require(items[2] as? [String: Any])
        lenient["kind"] = "underline"
        lenient["color"] = "chartreuse"
        lenient["createdAt"] = "2026-12-06T18:32:00Z"
        lenient["note"] = ""
        lenient["futureKey"] = true
        items[2] = lenient
        json["annotations"] = items

        let list = try #require(SyncBackup.decode(JSONSerialization.data(withJSONObject: json)).annotations)
        #expect(list.malformedCount == 3)
        #expect(list.items.count == 3)
        #expect(list.items[1].kind == .highlight)
        #expect(list.items[1].color == .amber)
        #expect(list.items[1].note == nil)
        #expect(plan(list).summary == AnnotationImportSummary(added: 3, alreadyHere: 0, unplaced: 3))

        json["annotations"] = ["not": "an array"]
        #expect(try SyncBackup.decode(JSONSerialization.data(withJSONObject: json)).annotations == nil)
    }

    @Test func filesThatCannotBeImportedSayWhy() {
        #expect(throws: AnnotationFileError.notAnnotations) { try AnnotationFile.read(Data("hello".utf8)) }
        #expect(throws: AnnotationFileError.unsupportedFormat(2)) {
            try AnnotationFile.read(Data(#"{"format":2,"annotations":[]}"#.utf8))
        }
        #expect(throws: AnnotationFileError.noAnnotations) { try AnnotationFile.read(Data(#"{"format":1}"#.utf8)) }
    }

    @Test func storedRowsReExportTheFixtureExactly() throws {
        let original = try AnnotationFile.read(fixture("annotations-shared")).annotations.items
        let stored = Annotation.imported(original, segments: segments)
        #expect(stored.map(\.cfiStart) == [
            "chapter-1#p0w1", "chapter-1#p0", "appendix-🌿#p0", "appendix-🌿#p0w1",
        ])
        #expect(stored.map(\.cfiEnd) == [
            "chapter-1#p0w1", "chapter-1#p0", "appendix-🌿#p0", "appendix-🌿#p0w2",
        ])
        #expect(stored[3].wordSpan?.words == 1...2)
        #expect(Annotation.shared(stored.reversed(), segments: segments) == original)
    }

    @Test func localAnchorsExportAsParagraphOffsets() throws {
        let word = Annotation(cfiStart: "chapter-1#p0w2", cfiEnd: "chapter-1#p0w2", color: .rose)
        let paragraph = Annotation(cfiStart: "appendix-🌿#p0", cfiEnd: "appendix-🌿#p0", kind: .bookmark)
        let gone = Annotation(cfiStart: "missing#p0", cfiEnd: "missing#p0", kind: .bookmark)
        let items = Annotation.shared([gone, paragraph, word], segments: segments)
        #expect(items.map(\.id) == [word.id.uuidString, paragraph.id.uuidString])
        #expect(items[0].quote == "Ishmael.")
        #expect(items[0].quoteStart == 8)
        #expect(items[0].quoteEnd == 16)
        #expect(items[0].note == nil)
        #expect(items[1].quote == "Café déjà vu.")
        #expect(items[1].quoteStart == nil)
    }

    @Test func rangesMoveToTheClosestMatchingText() throws {
        let local = [TextSegment(id: "c", text: "one\u{00A0}two and then one two again")]
        func placed(_ quote: String, _ start: Int, _ end: Int) -> [Int?]? {
            let plan = AnnotationMerge.plan(
                SharedAnnotationList([item(segment: "c", quote: quote, start: start, end: end)]),
                existing: [], existingIDs: [], segments: local, sameBook: false
            )
            return plan.additions.first.map { [$0.quoteStart, $0.quoteEnd] }
        }
        #expect(placed("one two", 0, 7) == [0, 7])
        #expect(placed("one two", 14, 21) == [17, 24])
        #expect(placed("one two", 5, 12) == [0, 7])
        #expect(placed("one \u{2009} two", 900, 909) == [17, 24])
        #expect(placed("three", 0, 5) == nil)
        #expect(placed(" ", 3, 4) == nil)
    }

    @Test func anchorsThatCannotBePlacedAreCounted() throws {
        let whole = item(segment: "chapter-1", quote: "Different words.")
        let list = SharedAnnotationList([
            whole,
            item(id: "no-segment", segment: "nowhere", quote: "Call me Ishmael."),
            item(id: "no-paragraph", segment: "chapter-1", paragraph: 4, quote: "Gone."),
        ])
        // Same words: the anchor is trusted. Different words: the text must match.
        #expect(plan(list).summary == AnnotationImportSummary(added: 1, alreadyHere: 0, unplaced: 2))
        #expect(plan(list, sameBook: false).summary == AnnotationImportSummary(added: 0, alreadyHere: 0, unplaced: 3))
        let matching = SharedAnnotationList([item(segment: "chapter-1", quote: "Call  me Ishmael.")])
        #expect(plan(matching, sameBook: false).summary.added == 1)
    }

    @Test(arguments: [true, false])
    func aShiftedParagraphIndexFollowsTheQuote(sameBook: Bool) {
        let local = [TextSegment(id: "c", text: "Alpha one.\n\nBeta two.\n\nGamma three.\n\nBeta two.")]
        func landed(_ paragraph: Int, _ quote: String, _ start: Int? = nil, _ end: Int? = nil) -> [Int?]? {
            AnnotationMerge.plan(
                SharedAnnotationList([item(segment: "c", paragraph: paragraph, quote: quote, start: start, end: end)]),
                existing: [], existingIDs: [], segments: local, sameBook: sameBook
            ).additions.first.map { [$0.paragraphIndex, $0.quoteStart, $0.quoteEnd] }
        }
        // Off by one in either direction, for a whole paragraph and a range.
        #expect(landed(1, "Gamma three.") == [2, nil, nil])
        #expect(landed(3, "Gamma three.") == [2, nil, nil])
        #expect(landed(1, "three", 6, 11) == [2, 6, 11])
        #expect(landed(1, "three", 0, 5) == [2, 6, 11])
        // The closest of two matches, the earlier one on a tie.
        #expect(landed(2, "Beta two.") == [1, nil, nil])
        #expect(landed(9, "Beta two.") == [3, nil, nil])
        // The indexed paragraph wins when it matches.
        #expect(landed(3, "Beta two.") == [3, nil, nil])
        // Found nowhere: only a whole paragraph of the same book keeps its place.
        #expect(landed(0, "Nowhere.") == (sameBook ? [0, nil, nil] : nil))
        #expect(landed(0, "Nowhere", 0, 7) == nil)
        #expect(landed(9, "Nowhere.") == nil)
    }

    @Test func manyUnmatchedItemsInOneLongSegmentStillResolve() {
        let text = (0..<1500).map { "Paragraph number \($0) of a long book." }.joined(separator: "\n\n")
        var items = (0..<300).map { index in
            index.isMultiple(of: 2)
                ? item(id: "lost-\(index)", segment: "c", paragraph: index, quote: "Not in this book \(index).")
                : item(id: "gone-\(index)", segment: "c", paragraph: index, quote: "absent \(index)", start: 0, end: 8)
        }
        // Found from far away, from inside and from past the end.
        items.append(item(id: "far", segment: "c", paragraph: 0, quote: "number 1499 ", start: 0, end: 12))
        items.append(item(id: "past", segment: "c", paragraph: 2_000_000_000, quote: "Paragraph number 3 of a long book."))
        let plan = AnnotationMerge.plan(
            SharedAnnotationList(items), existing: [], existingIDs: [],
            segments: [TextSegment(id: "c", text: text)], sameBook: false
        )
        #expect(plan.summary == AnnotationImportSummary(added: 2, alreadyHere: 0, unplaced: 300))
        #expect(plan.additions.map(\.paragraphIndex) == [1499, 3])
        #expect(plan.additions.first?.quoteStart == 10)
    }

    @Test func mergeSkipsMatchingIDsAndMatchingAnchors() throws {
        let incoming = try AnnotationFile.read(fixture("annotations-shared")).annotations
        #expect(plan(incoming).summary == AnnotationImportSummary(added: 4, alreadyHere: 0, unplaced: 0))
        let again = plan(incoming, existing: incoming.items)
        #expect(again.additions.isEmpty)
        #expect(again.summary == AnnotationImportSummary(added: 0, alreadyHere: 4, unplaced: 0))

        // Same anchor and note under another id and color is already here.
        var twin = incoming.items[0]
        twin.id = "other-device"
        twin.color = .slate
        var noted = twin
        noted.id = "with-note"
        noted.note = "why"
        let file = SharedAnnotationList([twin, noted, noted, incoming.items[1], incoming.items[1]])
        let merged = plan(file, existing: [incoming.items[0]])
        #expect(merged.additions.map(\.id) == ["with-note", "lq3f9k2note"])
        #expect(merged.summary == AnnotationImportSummary(added: 2, alreadyHere: 3, unplaced: 0))

        // An id match wins even when the local row has no portable form.
        let hidden = AnnotationMerge.plan(
            SharedAnnotationList([twin]), existing: [], existingIDs: ["other-device"],
            segments: segments, sameBook: true
        )
        #expect(hidden.summary.alreadyHere == 1)
    }

    @Test func oneRemovalTakesOneWordHighlight() {
        let range = Annotation(cfiStart: "c#p0w1", cfiEnd: "c#p0w4")
        let single = Annotation(cfiStart: "c#p0w2", cfiEnd: "c#p0w2")
        let elsewhere = Annotation(cfiStart: "c#p1w2", cfiEnd: "c#p1w2")
        func removed(_ word: Int, from rows: [Annotation]) -> [UUID] {
            // What a removal takes is what is drawn on that word.
            Annotation.wordHighlights(in: rows, segmentID: "c", paragraphIndex: 0)[word].map { [$0.id] } ?? []
        }
        #expect(removed(2, from: [range, single, elsewhere]) == [single.id])
        #expect(removed(2, from: [single, range]) == [single.id])
        #expect(removed(3, from: [range, single]) == [range.id])
        #expect(removed(9, from: [range, single]) == [])
    }

    @Test func overlappingHighlightsShowTheNarrowestThenNewest() {
        func mark(_ first: Int, _ last: Int, at time: Double) -> Annotation {
            Annotation(
                cfiStart: "c#p0w\(first)", cfiEnd: "c#p0w\(last)", createdAt: Date(timeIntervalSince1970: time)
            )
        }
        let wide = mark(0, 5, at: 9)
        let older = mark(2, 3, at: 1)
        let newer = mark(3, 4, at: 2)
        let expected: [UUID?] = [wide.id, wide.id, older.id, newer.id, newer.id, wide.id]
        let orders: [[Annotation]] = [[wide, older, newer], [newer, older, wide], [older, wide, newer]]
        for rows in orders {
            let shown = Annotation.wordHighlights(in: rows, segmentID: "c", paragraphIndex: 0)
            let ids: [UUID?] = (0...5).map { shown[$0]?.id }
            #expect(ids == expected)
        }
    }

    @Test func oneRemovalTakesEveryBookmarkAtTheParagraph() {
        // Two bookmarks on one paragraph, as an import or restore can leave.
        let noted = Annotation(
            cfiStart: "c#p0", cfiEnd: "c#p0", kind: .bookmark, note: "from the tablet",
            createdAt: Date(timeIntervalSince1970: 2)
        )
        let plain = Annotation(
            cfiStart: "c#p0", cfiEnd: "c#p0", kind: .bookmark, createdAt: Date(timeIntervalSince1970: 1)
        )
        let elsewhere = Annotation(cfiStart: "c#p1", cfiEnd: "c#p1", kind: .bookmark)
        let highlight = Annotation(cfiStart: "c#p0", cfiEnd: "c#p0", kind: .highlight)
        for rows in [[noted, plain, elsewhere, highlight], [highlight, elsewhere, plain, noted]] {
            var deleted: Set<UUID> = []
            #expect(Annotation.removeBookmarks(in: rows, at: ["c#p0"]) { deleted.insert($0.id) })
            #expect(deleted == [noted.id, plain.id])
        }
        var none: [UUID] = []
        #expect(!Annotation.removeBookmarks(in: [elsewhere, highlight], at: ["c#p0"]) { none.append($0.id) })
        #expect(none.isEmpty)
    }

    /// ReaderView.toggleBookmark: Remove Bookmark takes every duplicate and
    /// adds nothing; Bookmark on a paragraph without one adds exactly one.
    @Test func paragraphToggleRemovesEveryDuplicateOrAddsOne() {
        let first = Annotation(cfiStart: "c#p0", cfiEnd: "c#p0", kind: .bookmark)
        let second = Annotation(cfiStart: "c#p0", cfiEnd: "c#p0", kind: .bookmark, note: "restored")
        let elsewhere = Annotation(cfiStart: "c#p1", cfiEnd: "c#p1", kind: .bookmark)
        var deleted: Set<UUID> = []
        var added = 0
        Annotation.toggleBookmark(
            in: [first, elsewhere, second], at: "c#p0", delete: { deleted.insert($0.id) }, add: { added += 1 }
        )
        #expect(deleted == [first.id, second.id])
        #expect(added == 0)
        deleted = []
        Annotation.toggleBookmark(in: [elsewhere], at: "c#p0", delete: { deleted.insert($0.id) }, add: { added += 1 })
        #expect(deleted.isEmpty)
        #expect(added == 1)
    }

    @Test func anIDSkippedForItsAnchorStaysSeen() throws {
        let incoming = try AnnotationFile.read(fixture("annotations-shared")).annotations.items
        var twin = incoming[0]
        twin.id = "other-device"
        var reused = incoming[2]
        reused.id = "other-device"
        let merged = plan(SharedAnnotationList([twin, reused]), existing: [incoming[0]])
        #expect(merged.additions.isEmpty)
        #expect(merged.summary == AnnotationImportSummary(added: 0, alreadyHere: 2, unplaced: 0))
    }

    @Test func theResultLineMatchesTheSharedWording() {
        func line(_ added: Int, _ here: Int, _ lost: Int) -> String {
            AnnotationImportSummary(added: added, alreadyHere: here, unplaced: lost).message
        }
        #expect(line(12, 3, 0) == "Added 12 highlights and notes, 3 were already here")
        #expect(line(1, 1, 0) == "Added 1 highlight or note, 1 was already here")
        #expect(line(0, 0, 2) == "Added 0 highlights and notes, 2 could not be placed")
    }

    private func plan(
        _ list: SharedAnnotationList, existing: [SharedAnnotation] = [], sameBook: Bool = true
    ) -> AnnotationMerge.Plan {
        AnnotationMerge.plan(
            list, existing: existing, existingIDs: Set(existing.map(\.id)), segments: segments, sameBook: sameBook
        )
    }

    private func item(
        id: String = "one", segment: String, paragraph: Int = 0, quote: String, start: Int? = nil, end: Int? = nil
    ) -> SharedAnnotation {
        SharedAnnotation(
            id: id, kind: .highlight, color: .amber, note: nil, quote: quote, segmentId: segment,
            paragraphIndex: paragraph, quoteStart: start, quoteEnd: end, createdAt: Date(timeIntervalSince1970: 1)
        )
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources"))
        return try Data(contentsOf: url)
    }
}

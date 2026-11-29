import XCTest
@testable import TranscriptCore

// LTR-36: bookmarks.json, numbering, Clock A arithmetic, Review placement, Copy with
// Bookmarks, and the bookmarks' path through save, recovery, folder safety and Review.
final class BookmarksFileTests: XCTestCase {
    private let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    func testEncodingIsDeterministicAndRoundTrips() throws {
        let file = BookmarksFile(recordingID: id, bookmarks: [.init(number: 1, milliseconds: 724_120), .init(number: 2, milliseconds: 5)])
        let data = try file.encoded()
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"bookmarks":[{"milliseconds":724120,"number":1},{"milliseconds":5,"number":2}],"recordingID":"6F9619FF-8B86-D011-B42D-00C04FC964FF","schemaVersion":1}"# + "\n")
        XCTAssertEqual(try file.encoded(), data)
        XCTAssertEqual(try BookmarksFile.decode(data), file)
    }

    func testDecodingFailsClosed() throws {
        func json(_ s: String) -> Data { Data(s.utf8) }
        let ok = #""recordingID":"6F9619FF-8B86-D011-B42D-00C04FC964FF""#
        XCTAssertThrowsError(try BookmarksFile.decode(json("not json"))) { XCTAssertEqual($0 as? BookmarksError, .invalid) }
        XCTAssertThrowsError(try BookmarksFile.decode(json(#"{"schemaVersion":2,"#+ok+#","bookmarks":[]}"#))) {
            XCTAssertEqual($0 as? BookmarksError, .unsupportedSchemaVersion(2))
        }
        XCTAssertThrowsError(try BookmarksFile.decode(json(#"{"schemaVersion":1,"bookmarks":[]}"#)), "no recording ID")
        XCTAssertThrowsError(try BookmarksFile.decode(json(#"{"schemaVersion":1,"#+ok+#","bookmarks":[{"number":1,"milliseconds":1},{"number":1,"milliseconds":2}]}"#)), "repeated number")
        XCTAssertThrowsError(try BookmarksFile.decode(json(#"{"schemaVersion":1,"#+ok+#","bookmarks":[{"number":0,"milliseconds":1}]}"#)), "number 0")
        XCTAssertThrowsError(try BookmarksFile.decode(json(#"{"schemaVersion":1,"#+ok+#","bookmarks":[{"number":1,"milliseconds":-1}]}"#)), "negative time")
        XCTAssertThrowsError(try BookmarksFile.decode(Data(count: BookmarksFile.maximumBytes + 1))) { XCTAssertEqual($0 as? BookmarksError, .tooLarge) }
    }

    func testNumbersCountOnFromTheHighestEvenAfterAGap() {
        var file = BookmarksFile(recordingID: id)
        XCTAssertEqual(file.nextNumber, 1)
        let (one, first) = file.adding(milliseconds: 1000); file = one
        let (two, second) = file.adding(milliseconds: 2000); file = two
        XCTAssertEqual([first.number, second.number], [1, 2])
        file.bookmarks.removeFirst()
        XCTAssertEqual(file.adding(milliseconds: 3000).bookmark.number, 3)
    }

    func testClockAMillisecondsAreRoundedAndNeverNegative() {
        XCTAssertEqual(BookmarksFile.milliseconds(clockNow: 286_054.122_278 + 12.3456, sessionStart: 286_054.122_278), 12_346)
        XCTAssertEqual(BookmarksFile.milliseconds(clockNow: 10, sessionStart: 10), 0)
        XCTAssertNil(BookmarksFile.milliseconds(clockNow: 9.999, sessionStart: 10))
        XCTAssertNil(BookmarksFile.milliseconds(clockNow: .nan, sessionStart: 10))
    }

    func testLabelUsesTheRecordingClock() {
        XCTAssertEqual(RecordingBookmark(number: 3, milliseconds: 724_400).label, "Bookmark 3 · 00:12:04")
    }

    func testStateReadsValidFilesAndReportsBadOnes() throws {
        let file = BookmarksFile(recordingID: id, bookmarks: [.init(number: 2, milliseconds: 9000), .init(number: 1, milliseconds: 1000)])
        XCTAssertEqual(BookmarkState.read(nil), .none)
        XCTAssertEqual(BookmarkState.read(try BookmarksFile(recordingID: id).encoded()), .none, "an empty list shows nothing")
        XCTAssertEqual(BookmarkState.read(Data("x".utf8)), .unreadable)
        let state = BookmarkState.read(try file.encoded())
        XCTAssertEqual(state.bookmarks.map(\.number), [1, 2], "in time order")
    }
}

final class BookmarkPlacementTests: XCTestCase {
    private let lines = [
        ReviewLine(text: "A", start: 10.0, end: 11.0),
        ReviewLine(text: "untimed", start: nil, end: nil),
        ReviewLine(text: "B", start: 14.0, end: 15.0),
        ReviewLine(text: "C", start: 30.0, end: 31.0),
    ]

    private func line(at seconds: Double) -> Int? {
        BookmarkPlacement.place([.init(number: 1, milliseconds: Int(seconds * 1000))], lines: lines, audioDuration: 60)[0].line
    }

    func testContainingLineWins() {
        XCTAssertEqual(line(at: 10.5), 0)
        XCTAssertEqual(line(at: 14.0), 2, "the start is inside")
        XCTAssertEqual(line(at: 15.0), 2, "the end is inside")
    }

    func testOtherwiseTheNearestLineWithinTwoSeconds() {
        XCTAssertEqual(line(at: 12.9), 2, "1.1 s before B beats 1.9 s after A")
        XCTAssertEqual(line(at: 11.2), 0)
        XCTAssertEqual(line(at: 28.0), 3, "exactly 2 s before C")
        XCTAssertEqual(line(at: 12.5), 0, "a tie goes to the earlier line")
    }

    func testOutsideTheWindowOrWithoutTimingItIsUnanchored() {
        XCTAssertNil(line(at: 20.0))
        XCTAssertNil(line(at: 33.5))
        XCTAssertNil(BookmarkPlacement.place([.init(number: 1, milliseconds: 10_500)], lines: [], audioDuration: 60)[0].line)
        let broken = [ReviewLine(text: "x", start: .nan, end: 11), ReviewLine(text: "y", start: -1, end: 11)]
        XCTAssertNil(BookmarkPlacement.place([.init(number: 1, milliseconds: 10_500)], lines: broken, audioDuration: 60)[0].line)
    }

    func testPlayableOnlyInsideTheAudioAndNeverClamped() {
        let marks = [RecordingBookmark(number: 1, milliseconds: 29_000), RecordingBookmark(number: 2, milliseconds: 30_000), RecordingBookmark(number: 3, milliseconds: 45_000)]
        let placed = BookmarkPlacement.place(marks, lines: lines, audioDuration: 30)
        XCTAssertEqual(placed.map(\.isPlayable), [true, false, false])
        XCTAssertEqual(placed.map(\.bookmark), marks, "times are kept as recorded")
        XCTAssertEqual(placed[1].line, 3, "a tail mark is still placed for display")
        XCTAssertFalse(BookmarkPlacement.place(marks, lines: lines, audioDuration: nil)[0].isPlayable, "no audio")
    }
}

final class BookmarkExportTests: XCTestCase {
    private let marks = [RecordingBookmark(number: 2, milliseconds: 90_000), RecordingBookmark(number: 1, milliseconds: 5_000)]

    func testStandardCopyIsTheUnchangedPrefixAndNothingIsAddedWithoutMarks() throws {
        let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        let goldens = (FileManager.default.enumerator(at: fixtures, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "md" }
        XCTAssertFalse(goldens.isEmpty)
        for url in goldens {
            let text = try String(contentsOf: url, encoding: .utf8)
            let standard = TranscriptMarkdown.withoutFrontmatter(text)
            XCTAssertEqual(BookmarkExport.copyText(markdown: text, bookmarks: [], audioDuration: 60), standard, url.lastPathComponent)
            let withMarks = BookmarkExport.copyText(markdown: text, bookmarks: marks, audioDuration: nil)
            XCTAssertTrue(withMarks.hasPrefix(standard), url.lastPathComponent)
            XCTAssertEqual(Data(withMarks.utf8).prefix(Data(standard.utf8).count), Data(standard.utf8), "byte for byte")
        }
    }

    func testTheAppendixFollowsTheYAMLStrippedTextInTimeOrder() {
        let text = "---\nsource: \"x.m4a\"\n---\n\n# Talk\n\nHello.\n"
        XCTAssertEqual(BookmarkExport.copyText(markdown: text, bookmarks: marks, audioDuration: 60),
                       "# Talk\n\nHello.\n\n## Bookmarks\n\n- Bookmark 1 · 00:00:05\n- Bookmark 2 · 00:01:30 (not in the saved audio)\n")
        XCTAssertEqual(BookmarkExport.copyText(markdown: "# T\n\nNo newline", bookmarks: [marks[1]], audioDuration: nil),
                       "# T\n\nNo newline\n\n## Bookmarks\n\n- Bookmark 1 · 00:00:05\n")
    }
}

final class BookmarkLibraryTests: ManagedLibraryCase {
    private func stagedRecording(withBookmarks: Bool) throws -> URL {
        let staged = try write("recorded", "staging/recording.m4a")
        if withBookmarks {
            let file = BookmarksFile(recordingID: UUID(), bookmarks: [.init(number: 1, milliseconds: 1500)])
            try file.encoded().write(to: staged.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName))
        }
        return staged
    }

    func testSavingARecordingCarriesItsBookmarksAndLeavesEntryJSONAlone() throws {
        let staged = try stagedRecording(withBookmarks: true)
        let stagedBookmarks = try Data(contentsOf: staged.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName))
        let audio = try LibraryOperations.saveRecording(staged, baseName: "Recording A", in: folder, startedAt: created)
        let entry = audio.deletingLastPathComponent()
        XCTAssertEqual(try Data(contentsOf: entry.appendingPathComponent(BookmarksFile.fileName)), stagedBookmarks)
        XCTAssertEqual(EntryMetadata.read(in: entry), .valid(EntryMetadata(createdAt: created)), "entry.json has no bookmark data")
        XCTAssertEqual(try scan().untranscribed.map(\.audio), [audio], "still a recording waiting for its language (LTR-72)")
    }

    func testARecordingWithoutBookmarksGetsNoFile() throws {
        let audio = try LibraryOperations.saveRecording(try stagedRecording(withBookmarks: false), baseName: "Recording B", in: folder, startedAt: created)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName).path))
    }

    func testAFailedSaveKeepsAudioAndBookmarksTogetherInStaging() throws {
        let staged = try stagedRecording(withBookmarks: true)
        let missingParent = folder.appendingPathComponent("gone", isDirectory: true)
        XCTAssertThrowsError(try LibraryOperations.saveRecording(staged, baseName: "R", in: missingParent, startedAt: created))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName).path))
    }

    func testBookmarksFileIsAppOwnedInAFolder() throws {
        try makeEntry("Talk", in: "Work")
        try write("{}", "Work/Talk/\(BookmarksFile.fileName)")
        let work = LibraryFolder.current(at: folder.appendingPathComponent("Work"))
        XCTAssertEqual(try LibraryOperations.inspect(work), .init(entryCount: 1, unmanaged: []))
    }

    func testReviewReadsAnEntrysBookmarksAndReportsABadFile() throws {
        try makeEntry("Talk")
        let item = try entry("Talk")
        XCTAssertEqual(try TranscriptReview.load(item).bookmarks, .none)
        let file = BookmarksFile(recordingID: UUID(), bookmarks: [.init(number: 1, milliseconds: 2500)])
        let url = item.entryFolderURL.appendingPathComponent(BookmarksFile.fileName)
        try file.encoded().write(to: url)
        XCTAssertEqual(try TranscriptReview.load(item).bookmarks, .valid(file))
        try Data("broken".utf8).write(to: url)
        XCTAssertEqual(try TranscriptReview.load(item).bookmarks, .unreadable)
    }

    func testStagingInfoKeepsTheRecordingIDAndReadsOlderFiles() throws {
        let dir = try mkdirTemp()
        let id = UUID()
        try StagedRecording.write(.init(baseName: "R", startedAt: created, recordingID: id), in: dir)
        XCTAssertEqual(StagedRecording.readInfo(in: dir)?.recordingID, id)
        try Data(#"{"schemaVersion":1,"baseName":"R","startedAt":"2026-01-01T00:00:00Z"}"#.utf8).write(to: dir.appendingPathComponent(StagedRecording.infoName))
        XCTAssertNotNil(StagedRecording.readInfo(in: dir))
        XCTAssertNil(StagedRecording.readInfo(in: dir)?.recordingID)
    }

    private func mkdirTemp() throws -> URL {
        let url = folder.appendingPathComponent("info-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

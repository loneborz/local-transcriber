import Foundation

// Numbered recording bookmarks (LTR-36, doc-3 Addendum 12 B). A recording's marks
// live in `bookmarks.json`: in the recording's staging folder while it records, then
// in its entry folder next to the audio. The canonical Markdown and the timing
// sidecar never contain them.
//
// {
//   "bookmarks": [ { "milliseconds": 724120, "number": 1 } ],
//   "recordingID": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
//   "schemaVersion": 1
// }
//
// `milliseconds` is recording-relative: Clock A, the capturing stream's
// synchronization clock at the action minus the writer's session start (LTR-78).
nonisolated struct RecordingBookmark: Codable, Equatable, Hashable, Sendable {
    var number: Int
    var milliseconds: Int

    var seconds: Double { Double(milliseconds) / 1000 }

    // "Bookmark 3 · 00:12:04" (hours always shown, as in the recording's elapsed time).
    var label: String { "Bookmark \(number) · \(RecognitionProgress.clock(seconds))" }
}

nonisolated enum BookmarksError: Error, Equatable {
    case tooLarge
    case unsupportedSchemaVersion(Int)
    case invalid
}

nonisolated struct BookmarksFile: Codable, Equatable, Sendable {
    static let fileName = "bookmarks.json"
    static let currentSchemaVersion = 1
    // Far above any real recording (a mark a second for 3 h is about 150 KB).
    static let maximumBytes = 512 * 1024

    var schemaVersion = Self.currentSchemaVersion
    var recordingID: UUID
    var bookmarks: [RecordingBookmark] = []

    init(recordingID: UUID, bookmarks: [RecordingBookmark] = []) {
        self.recordingID = recordingID
        self.bookmarks = bookmarks
    }

    // The next number: one above the highest so far, so numbers never repeat even
    // when a recovered recording kept a gap.
    var nextNumber: Int { (bookmarks.map(\.number).max() ?? 0) + 1 }

    func adding(milliseconds: Int) -> (file: BookmarksFile, bookmark: RecordingBookmark) {
        let bookmark = RecordingBookmark(number: nextNumber, milliseconds: milliseconds)
        var file = self
        file.bookmarks.append(bookmark)
        return (file, bookmark)
    }

    // Sorted keys, compact, trailing newline: equal marks give equal bytes.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    // Fails closed: a file that is too large, of another schema version, or with a
    // non-positive or repeated number or a negative time is refused whole.
    static func decode(_ data: Data) throws -> BookmarksFile {
        guard data.count <= maximumBytes else { throw BookmarksError.tooLarge }
        struct Version: Decodable { var schemaVersion: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: data) else { throw BookmarksError.invalid }
        guard version.schemaVersion == currentSchemaVersion else {
            throw BookmarksError.unsupportedSchemaVersion(version.schemaVersion)
        }
        guard let file = try? JSONDecoder().decode(BookmarksFile.self, from: data) else { throw BookmarksError.invalid }
        let numbers = file.bookmarks.map(\.number)
        guard numbers.allSatisfy({ $0 > 0 }), Set(numbers).count == numbers.count,
              file.bookmarks.allSatisfy({ $0.milliseconds >= 0 }) else { throw BookmarksError.invalid }
        return file
    }

    // Recording-relative milliseconds from Clock A's two readings (seconds); nil
    // before the session start, so a mark can never be negative.
    static func milliseconds(clockNow: Double, sessionStart: Double) -> Int? {
        let elapsed = clockNow - sessionStart
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        return Int((elapsed * 1000).rounded())
    }
}

// What Review knows about an entry's bookmarks.
nonisolated enum BookmarkState: Equatable, Sendable {
    case none
    case valid(BookmarksFile)
    // Present but unreadable, too large, of another version or inconsistent: the
    // transcript is shown without bookmarks and a short status says so.
    case unreadable

    var bookmarks: [RecordingBookmark] {
        if case .valid(let file) = self { return file.bookmarks.sorted { ($0.milliseconds, $0.number) < ($1.milliseconds, $1.number) } }
        return []
    }

    static func read(_ data: Data?) -> BookmarkState {
        guard let data else { return .none }
        guard let file = try? BookmarksFile.decode(data) else { return .unreadable }
        return file.bookmarks.isEmpty ? .none : .valid(file)
    }
}

// Where Review shows a bookmark (doc-3 Addendum 12 B.2). Placement is visual only:
// playback always seeks to the exact recorded instant.
nonisolated enum BookmarkPlacement {
    static let window = 2.0

    struct Placed: Equatable, Sendable {
        var bookmark: RecordingBookmark
        // The line it is shown with, or nil for the unanchored list.
        var line: Int?
        // False when there is no playable audio or the instant lies outside it.
        var isPlayable: Bool
    }

    // The line whose span contains the time; otherwise the nearest line whose span
    // is within `window` seconds (the earlier line on a tie); otherwise none. Lines
    // without a valid start never anchor.
    static func place(_ bookmarks: [RecordingBookmark], lines: [ReviewLine], audioDuration: Double?) -> [Placed] {
        let spans: [(index: Int, start: Double, end: Double)] = lines.enumerated().compactMap { index, line in
            guard let start = line.start, start.isFinite, start >= 0 else { return nil }
            let end = line.end.flatMap { $0.isFinite ? max($0, start) : nil } ?? start
            return (index, start, end)
        }
        return bookmarks.map { bookmark in
            let time = bookmark.seconds
            var line: Int?
            if let containing = spans.first(where: { $0.start <= time && time <= $0.end }) {
                line = containing.index
            } else {
                var best: (distance: Double, start: Double, index: Int)?
                for span in spans {
                    let distance = time < span.start ? span.start - time : time - span.end
                    guard distance <= window else { continue }
                    if best == nil || (distance, span.start, span.index) < (best!.distance, best!.start, best!.index) {
                        best = (distance, span.start, span.index)
                    }
                }
                line = best?.index
            }
            return Placed(bookmark: bookmark, line: line, isPlayable: isPlayable(bookmark, audioDuration: audioDuration))
        }
    }

    // A recovered recording can hold marks past its saved audio; they stay listed
    // but are never moved or clamped onto the last sample.
    static func isPlayable(_ bookmark: RecordingBookmark, audioDuration: Double?) -> Bool {
        guard let audioDuration, audioDuration.isFinite, audioDuration > 0 else { return false }
        return bookmark.seconds < audioDuration
    }
}

// Copy with Bookmarks (doc-3 Addendum 12 B.6): exactly what standard Copy gives
// (the file without a leading YAML block, LTR-37), then a timestamp appendix. The
// canonical Markdown on disk is never changed.
nonisolated enum BookmarkExport {
    static func copyText(markdown: String, bookmarks: [RecordingBookmark], audioDuration: Double?) -> String {
        let standard = TranscriptMarkdown.withoutFrontmatter(markdown)
        guard !bookmarks.isEmpty else { return standard }
        let ordered = bookmarks.sorted { ($0.milliseconds, $0.number) < ($1.milliseconds, $1.number) }
        var appendix = "\n## Bookmarks\n\n"
        for bookmark in ordered {
            let missing = audioDuration != nil && !BookmarkPlacement.isPlayable(bookmark, audioDuration: audioDuration)
            appendix += "- \(bookmark.label)\(missing ? " (not in the saved audio)" : "")\n"
        }
        return standard + (standard.hasSuffix("\n") || standard.isEmpty ? "" : "\n") + appendix
    }
}

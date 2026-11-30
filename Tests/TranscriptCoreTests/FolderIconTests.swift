import XCTest
@testable import TranscriptCore

// LTR-94: folder icons are app metadata keyed by the folder's path relative to
// the output folder, kept in step with renames and removals.
final class FolderIconTests: XCTestCase {
    let root = URL(fileURLWithPath: "/Users/me/Transcriptions", isDirectory: true)
    let other = URL(fileURLWithPath: "/Volumes/Archive/Transcripts", isDirectory: true)
    let mic = FolderIcon(glyph: .symbol("mic.fill"), tint: .wine)
    let books = FolderIcon(glyph: .emoji("📚"), tint: .sage)

    func folder(_ name: String, in base: URL? = nil) -> URL {
        (base ?? root).appendingPathComponent(name, isDirectory: true)
    }

    func testTheKeyIsTheRelativePathAndOnlyInsideTheLibrary() {
        XCTAssertEqual(FolderIconStore.key(for: folder("Work"), in: root), "Work")
        XCTAssertNil(FolderIconStore.key(for: root, in: root))
        XCTAssertNil(FolderIconStore.key(for: folder("Work", in: other), in: root))
        XCTAssertNil(FolderIconStore.key(for: URL(fileURLWithPath: "/Users/me/TranscriptionsOld/Work"), in: root))
    }

    func testSetReadClearAndEachOutputFolderHasItsOwnIcons() {
        var store = FolderIconStore()
        store.set(mic, for: folder("Work"), in: root)
        store.set(books, for: folder("Work", in: other), in: other)
        XCTAssertEqual(store.icon(for: folder("Work"), in: root), mic)
        XCTAssertEqual(store.icon(for: folder("Work", in: other), in: other), books)
        XCTAssertNil(store.icon(for: folder("Life"), in: root))
        store.set(nil, for: folder("Work"), in: root)
        XCTAssertNil(store.icon(for: folder("Work"), in: root))
        XCTAssertEqual(store.byLibrary.keys.sorted(), [other.libraryKey], "an empty library entry is dropped")
    }

    func testRenameMovesTheIconAndPruneDropsFoldersThatAreGone() {
        var store = FolderIconStore()
        store.set(mic, for: folder("Work"), in: root)
        store.set(books, for: folder("Study"), in: root)
        store.rename(folder("Work"), to: folder("Clients"), in: root)
        XCTAssertNil(store.icon(for: folder("Work"), in: root))
        XCTAssertEqual(store.icon(for: folder("Clients"), in: root), mic)

        // "Study" was renamed in Finder: its key matches nothing any more.
        store.prune(keeping: [folder("Clients"), folder("Studies")], in: root)
        XCTAssertEqual(store.icon(for: folder("Clients"), in: root), mic)
        XCTAssertNil(store.icon(for: folder("Studies"), in: root))
        XCTAssertNil(store.icon(for: folder("Study"), in: root))
    }

    func testStoredDataRoundTripsAndDamagedDataReadsAsNoIcons() {
        var store = FolderIconStore()
        store.set(mic, for: folder("Work"), in: root)
        store.set(books, for: folder("Study"), in: root)
        XCTAssertEqual(FolderIconStore(data: store.encoded()), store)
        XCTAssertEqual(FolderIconStore(data: Data("not json".utf8)), FolderIconStore())
        XCTAssertEqual(FolderIconStore(data: nil), FolderIconStore())
    }

    // LTR-97: every inline grid emoji is accepted as is, once.
    func testEveryGridEmojiPassesTheOneEmojiRule() {
        XCTAssertEqual(FolderIconChoices.emojis.count, 40)
        XCTAssertEqual(Set(FolderIconChoices.emojis).count, FolderIconChoices.emojis.count)
        for emoji in FolderIconChoices.emojis {
            XCTAssertEqual(FolderIconChoices.emoji(from: emoji), emoji)
        }
    }

    func testOnlyAnEmojiIsAcceptedAndOnlyTheFirstOne() {
        XCTAssertEqual(FolderIconChoices.emoji(from: "📚"), "📚")
        XCTAssertEqual(FolderIconChoices.emoji(from: " 🎙️ extra"), "🎙️")
        XCTAssertEqual(FolderIconChoices.emoji(from: "👩‍💻"), "👩‍💻")
        XCTAssertEqual(FolderIconChoices.emoji(from: "🇳🇱"), "🇳🇱")
        XCTAssertNil(FolderIconChoices.emoji(from: "A"))
        XCTAssertNil(FolderIconChoices.emoji(from: "1"))
        XCTAssertNil(FolderIconChoices.emoji(from: "#"))
        XCTAssertNil(FolderIconChoices.emoji(from: ""))
    }

    func testTheCuratedSetIsDistinctAndSized() {
        XCTAssertEqual(Set(FolderIconChoices.symbols).count, FolderIconChoices.symbols.count)
        XCTAssertTrue((30...40).contains(FolderIconChoices.symbols.count))
    }
}

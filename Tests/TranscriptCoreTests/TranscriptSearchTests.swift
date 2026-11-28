import XCTest
@testable import TranscriptCore

final class TranscriptSearchTests: XCTestCase {
    private func found(_ query: String, _ rows: [String]) -> [String] {
        TranscriptSearch.matches(of: query, in: rows).map { "\($0.row):\(rows[$0.row][$0.range])" }
    }

    func testMatchesAreCaseInsensitiveInReadingOrder() {
        XCTAssertEqual(found("the", ["The cat and THE dog.", "nothing", "a theme"]),
                       ["0:The", "0:THE", "2:the"])
    }

    func testMatchesNonLatinScripts() {
        XCTAssertEqual(found("привет", ["Привет, мир. ПРИВЕТ!"]), ["0:Привет", "0:ПРИВЕТ"])
        XCTAssertEqual(found("één", ["Eén, Één"]), ["0:Één"], "case-insensitive only, not accent-insensitive")
    }

    func testMatchesDoNotOverlap() {
        XCTAssertEqual(found("aa", ["aaaa a"]).count, 2)
    }

    func testEmptyOrBlankQueryMatchesNothing() {
        XCTAssertEqual(found("", ["text"]), [])
        XCTAssertEqual(found("  ", ["two  spaces"]), [])
        XCTAssertEqual(found("x", []), [])
        XCTAssertEqual(found("x", [""]), [])
    }

    func testQueryWithSpacesMatchesAcrossWords() {
        XCTAssertEqual(found("cat AND", ["The cat and the dog."]), ["0:cat and"])
    }

    func testStepWrapsAroundBothWays() {
        XCTAssertEqual(TranscriptSearch.step(from: nil, forward: true, count: 3), 0)
        XCTAssertEqual(TranscriptSearch.step(from: nil, forward: false, count: 3), 2)
        XCTAssertEqual(TranscriptSearch.step(from: 0, forward: true, count: 3), 1)
        XCTAssertEqual(TranscriptSearch.step(from: 2, forward: true, count: 3), 0)
        XCTAssertEqual(TranscriptSearch.step(from: 0, forward: false, count: 3), 2)
        XCTAssertEqual(TranscriptSearch.step(from: 0, forward: true, count: 1), 0)
        XCTAssertNil(TranscriptSearch.step(from: nil, forward: true, count: 0))
        XCTAssertEqual(TranscriptSearch.step(from: 7, forward: true, count: 3), 0, "a stale index restarts")
    }

    func testStatus() {
        XCTAssertEqual(TranscriptSearch.status(count: 0, current: nil), "No matches")
        XCTAssertEqual(TranscriptSearch.status(count: 1, current: nil), "1 match")
        XCTAssertEqual(TranscriptSearch.status(count: 4, current: nil), "4 matches")
        XCTAssertEqual(TranscriptSearch.status(count: 4, current: 1), "2 of 4")
    }
}

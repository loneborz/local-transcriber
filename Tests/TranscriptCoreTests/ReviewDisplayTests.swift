import XCTest
@testable import TranscriptCore

final class ReviewDisplayTests: XCTestCase {
    func testApprovedSizesAndDefaults() {
        XCTAssertEqual(ReviewTextSize.allCases.map(\.rawValue), ["small", "medium", "large"])
        XCTAssertEqual(ReviewTextSize.allCases.map(\.pointSize), [12, 14, 17])
        XCTAssertEqual(ReviewDisplay.defaultTextSize, .medium)
        XCTAssertTrue(ReviewDisplay.showsTimestampsByDefault)
        XCTAssertNotEqual(ReviewDisplay.textSizeKey, ReviewDisplay.timestampsKey)
    }

    func testTimeIsPresentedWithoutInventingASeekTarget() {
        let line = ReviewLine(text: "A line.", start: 3_605.75, end: 3_608)
        XCTAssertEqual(ReviewLineTimestamp(line, playableDuration: nil).text, "1:00:05")
        XCTAssertNil(ReviewLineTimestamp(line, playableDuration: nil).seekLabel)
        XCTAssertNil(ReviewLineTimestamp(line, playableDuration: 3_605.75).seekLabel)
        XCTAssertEqual(ReviewLineTimestamp(line, playableDuration: 3_610).seekLabel, "Play from 1:00:05")
    }

    func testUntimedRowHasNeitherATimeNorASeekAction() {
        let line = ReviewLine(text: "No timing.", start: nil, end: nil)
        let timestamp = ReviewLineTimestamp(line, playableDuration: 20)
        XCTAssertNil(timestamp.text)
        XCTAssertNil(timestamp.seekLabel)
    }
}

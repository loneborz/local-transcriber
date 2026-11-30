import XCTest
@testable import TranscriptCore

// LTR-98: the live waveform's level normalization and its fixed-size history.
final class LiveLevelTests: XCTestCase {
    func testNormalizationMapsDecibelsOntoZeroToOne() {
        XCTAssertEqual(LiveLevel.normalized(rms: 1), 1)
        XCTAssertEqual(LiveLevel.normalized(rms: 0), 0)
        XCTAssertEqual(LiveLevel.normalized(rms: -1), 0)
        XCTAssertEqual(LiveLevel.normalized(rms: .nan), 0)
        XCTAssertEqual(LiveLevel.normalized(rms: 2), 1) // clipped, never above 1
        XCTAssertEqual(LiveLevel.normalized(rms: 0.001), 0) // -60 dB is below the floor
        XCTAssertEqual(LiveLevel.normalized(rms: pow(10, -25.0 / 20)), 0.5, accuracy: 0.0001) // -25 dB
        XCTAssertLessThan(LiveLevel.normalized(rms: 0.1), LiveLevel.normalized(rms: 0.2))
    }

    func testRMS() {
        XCTAssertEqual(LiveLevel.rms(sumOfSquares: 0, count: 0), 0)
        // A full-scale square wave: every sample ±1.
        XCTAssertEqual(LiveLevel.rms(sumOfSquares: 480, count: 480), 1)
        XCTAssertEqual(LiveLevel.rms(sumOfSquares: 0.25 * 100, count: 100), 0.5, accuracy: 0.0001)
    }

    func testHistoryKeepsTheLastValuesOldestFirst() {
        var history = LevelHistory(capacity: 3)
        XCTAssertEqual(history.values, [0, 0, 0])
        history.push(0.1)
        history.push(0.2)
        XCTAssertEqual(history.values, [0, 0.1, 0.2])
        history.push(0.3)
        history.push(0.4) // wraps: the oldest value drops out
        XCTAssertEqual(history.values, [0.2, 0.3, 0.4])
        XCTAssertEqual(history.capacity, 3)
    }

    func testHistoryClampsValues() {
        var history = LevelHistory(capacity: 3)
        history.push(2)
        history.push(-1)
        history.push(.nan)
        XCTAssertEqual(history.values, [1, 0, 0])
        XCTAssertEqual(LevelHistory(capacity: 0).capacity, 1)
    }
}

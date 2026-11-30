import XCTest
@testable import TranscriptCore

// LTR-98: the live waveform's level normalization, per-source metering, history and envelope.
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

    func testSourcesAreMeteredIndependently() {
        var levels = SourceLevels()
        levels.record(0.8, fromMicrophone: false) // app audio while the mic is silent
        levels.record(0.3, fromMicrophone: false)
        XCTAssertEqual(levels, SourceLevels(microphone: 0, app: 0.8))
        levels.record(0.5, fromMicrophone: true)
        XCTAssertEqual(levels, SourceLevels(microphone: 0.5, app: 0.8))
        XCTAssertEqual(levels.take(), SourceLevels(microphone: 0.5, app: 0.8))
        XCTAssertEqual(levels, SourceLevels()) // taking starts again from silence
        levels.record(0.6, fromMicrophone: true) // the mic while app audio is silent
        XCTAssertEqual(levels.take(), SourceLevels(microphone: 0.6, app: 0))
    }

    func testEachSourceFeedsItsOwnHistory() {
        var microphone = LevelHistory(capacity: 2)
        var app = LevelHistory(capacity: 2)
        for levels in [SourceLevels(microphone: 0, app: 0.7), SourceLevels(microphone: 0, app: 0.9)] {
            microphone.push(levels.microphone)
            app.push(levels.app)
        }
        XCTAssertEqual(microphone.values, [0, 0])
        XCTAssertEqual(app.values, [0.7, 0.9])
    }

    func testEnvelopeTapersToTheBaselineAtBothEdges() {
        XCTAssertEqual(LiveLevel.taper(0), 0)
        XCTAssertEqual(LiveLevel.taper(1), 0)
        XCTAssertEqual(LiveLevel.taper(0.5), 1)
        XCTAssertLessThan(LiveLevel.taper(0.05), LiveLevel.taper(0.1))
        let loud = [Float](repeating: 1, count: 8)
        XCTAssertEqual(LiveLevel.envelope(loud, at: 0), 0)
        XCTAssertEqual(LiveLevel.envelope(loud, at: 1), 0)
        XCTAssertEqual(LiveLevel.envelope(loud, at: 0.5), 1, accuracy: 0.0001)
        XCTAssertEqual(LiveLevel.envelope([0, 1, 0], at: 0.5), 1, accuracy: 0.0001)
        // Between samples the envelope eases, never overshooting either neighbour.
        let between = LiveLevel.envelope([0, 0, 1, 1], at: 0.5)
        XCTAssertEqual(between, 0.5, accuracy: 0.0001)
        XCTAssertEqual(LiveLevel.envelope([], at: 0.5), 0)
        XCTAssertEqual(LiveLevel.envelope([1], at: 0.5), 0)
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

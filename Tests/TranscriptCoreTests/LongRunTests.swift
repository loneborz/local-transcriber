import XCTest
@testable import TranscriptCore

// Cancellation, retry, failure stages, staging recovery and the power assertion (LTR-81).
final class LongRunTests: XCTestCase {
    // MARK: cancellation and retry decisions

    func testOnlyARunningJobCanBeCancelled() {
        XCTAssertTrue(JobStatus.running.canCancel)
        for status in [JobStatus.waiting, .complete, .failed, .cancelled] {
            XCTAssertFalse(status.canCancel, "\(status)")
        }
    }

    func testFailedAndCancelledJobsRetryCompleteOnesNever() {
        XCTAssertTrue(JobStatus.failed.canRetry)
        XCTAssertTrue(JobStatus.cancelled.canRetry)
        // A complete job is never retried, so a retry cannot write a second transcript.
        for status in [JobStatus.waiting, .running, .complete] {
            XCTAssertFalse(status.canRetry, "\(status)")
        }
    }

    func testARunningJobIsCancelledNotDismissed() {
        XCTAssertFalse(JobStatus.running.canDismiss)
        for status in [JobStatus.waiting, .complete, .failed, .cancelled] {
            XCTAssertTrue(status.canDismiss, "\(status)")
        }
    }

    func testCancelledIsSettledLikeFailedAndComplete() {
        XCTAssertEqual([JobStatus.waiting, .running, .complete, .failed, .cancelled].map(\.isSettled),
                       [false, false, true, true, true])
    }

    func testCancellationWinsOverAReturnedTranscriptAndOverErrors() {
        // A transcript that arrives after Cancel is never Complete (the LTR-80 truncation case).
        XCTAssertEqual(RunEnd.of(taskCancelled: true, threw: false), .cancelled)
        // An error caused by the cancellation is not a failure.
        XCTAssertEqual(RunEnd.of(taskCancelled: true, threw: true), .cancelled)
        XCTAssertEqual(RunEnd.of(taskCancelled: false, threw: true), .failed)
        XCTAssertEqual(RunEnd.of(taskCancelled: false, threw: false), .completed)
    }

    // MARK: failure stages

    func testFailureStageFollowsThePhase() {
        XCTAssertEqual(TranscriptionPhase.failureStage(nil), .prepare)
        XCTAssertEqual(TranscriptionPhase.failureStage(.preparingVideo), .prepare)
        XCTAssertEqual(TranscriptionPhase.failureStage(.preparingLanguage), .prepare)
        XCTAssertEqual(TranscriptionPhase.failureStage(.preparingModel), .prepare)
        XCTAssertEqual(TranscriptionPhase.failureStage(.transcribing), .transcribe)
    }

    func testEveryStageHasItsOwnTitle() {
        let titles = [JobStage.acquire, .prepare, .transcribe, .save].map(\.failureTitle)
        XCTAssertEqual(Set(titles).count, 4)
    }

    // MARK: staging recovery

    func testCaptureIsPreferredThenTheExportedRecording() {
        XCTAssertEqual(StagedRecording.source(captureSeconds: 120, recordingSeconds: 60), .capture)
        XCTAssertEqual(StagedRecording.source(captureSeconds: 120, recordingSeconds: nil), .capture)
        // Crash after the export finished and the capture was removed.
        XCTAssertEqual(StagedRecording.source(captureSeconds: nil, recordingSeconds: 60), .recording)
        // An unfragmented capture from an older build is not playable.
        XCTAssertEqual(StagedRecording.source(captureSeconds: nil, recordingSeconds: nil), .none)
        XCTAssertEqual(StagedRecording.source(captureSeconds: 0, recordingSeconds: 0), .none)
        XCTAssertEqual(StagedRecording.source(captureSeconds: .nan, recordingSeconds: .infinity), .none)
    }

    func testNamesSayRecoveredAndIncomplete() throws {
        let info = StagedRecording.Info(baseName: "Recording 2026-11-29 10.00.00 (Microphone)", startedAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(StagedRecording.recoveredName(info: info, fallbackDate: .now),
                       "Recording 2026-11-29 10.00.00 (Microphone) (recovered, incomplete)")
        XCTAssertEqual(StagedRecording.incompleteName("Recording X"), "Recording X (incomplete)")
        let fallback = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-29T12:34:56Z"))
        let name = StagedRecording.recoveredName(info: nil, fallbackDate: fallback)
        XCTAssertTrue(name.hasPrefix("Recording 2026-11-29 "), name)
        XCTAssertTrue(name.hasSuffix(" (recovered, incomplete)"), name)
    }

    func testInfoRoundTripsAndFailsClosed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertNil(StagedRecording.readInfo(in: folder))
        let info = StagedRecording.Info(baseName: "Recording A", startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try StagedRecording.write(info, in: folder)
        XCTAssertEqual(StagedRecording.readInfo(in: folder), info)

        try Data("{not json".utf8).write(to: folder.appendingPathComponent(StagedRecording.infoName))
        XCTAssertNil(StagedRecording.readInfo(in: folder))
        try Data(#"{"schemaVersion":2,"baseName":"B","startedAt":"2026-01-01T00:00:00Z"}"#.utf8)
            .write(to: folder.appendingPathComponent(StagedRecording.infoName))
        XCTAssertNil(StagedRecording.readInfo(in: folder))
    }

    func testOnlyUUIDNamedM4AFilesAreStaleExports() {
        XCTAssertTrue(StagedRecording.isStaleExport(name: "\(UUID().uuidString).m4a"))
        XCTAssertFalse(StagedRecording.isStaleExport(name: "\(UUID().uuidString).mov"))
        XCTAssertFalse(StagedRecording.isStaleExport(name: "Recording.m4a"))
        XCTAssertFalse(StagedRecording.isStaleExport(name: "LocalTranscriber-recording"))
        XCTAssertFalse(StagedRecording.isStaleExport(name: ".m4a"))
    }

    // MARK: power assertion

    func testOnlyAppAudioCaptureKeepsTheDisplayAwake() {
        let recording = KeepAwake.options(keepsDisplayAwake: false)
        XCTAssertTrue(recording.contains(.idleSystemSleepDisabled))
        XCTAssertFalse(recording.contains(.idleDisplaySleepDisabled))
        let appAudio = KeepAwake.options(keepsDisplayAwake: true)
        XCTAssertTrue(appAudio.contains(.idleSystemSleepDisabled))
        XCTAssertTrue(appAudio.contains(.idleDisplaySleepDisabled))
        let holder = KeepAwake(reason: "LongRunTests display", keepsDisplayAwake: true)
        holder.hold()
        XCTAssertTrue(holder.isHeld)
        holder.release()
        XCTAssertFalse(holder.isHeld)
    }

    func testKeepAwakeHoldsOneAssertionAndReleasesIt() {
        let keepAwake = KeepAwake(reason: "LongRunTests")
        XCTAssertFalse(keepAwake.isHeld)
        keepAwake.hold()
        keepAwake.hold()
        XCTAssertTrue(keepAwake.isHeld)
        keepAwake.release()
        XCTAssertFalse(keepAwake.isHeld)
        keepAwake.release()
        XCTAssertFalse(keepAwake.isHeld)
    }
}

import AppKit
import AVFoundation
import ScreenCaptureKit
import Synchronization
import os

enum RecorderError: LocalizedError {
    case microphoneDenied
    case screenCaptureDenied
    case appNotCapturable(String)
    case noDisplay
    case microphoneDidNotStart
    case microphoneFailed
    case microphoneDisconnected
    case writeFailed
    case noAudio
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "LocalScript isn’t allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .screenCaptureDenied:
            "LocalScript isn’t allowed to record app audio. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording."
        case .appNotCapturable(let name):
            "\(name) can’t be recorded right now. Make sure it is running and has a window open."
        case .noDisplay: "No display is available for capturing app audio."
        case .microphoneDidNotStart: "The microphone recording didn’t start."
        case .microphoneFailed: "The microphone recording failed."
        case .microphoneDisconnected: "The microphone was disconnected."
        case .writeFailed: "Part of the recording couldn’t be written."
        case .noAudio: "No audio was received."
        case .exportFailed: "The recording couldn’t be converted to M4A."
        }
    }
}

// Recording is one more input source. Audio is captured into app-local
// staging; only a finalized, validated file that has been saved into the output
// folder is handed on (`onSaved`), and ContentView adds it to the queue like a
// dropped file. Nothing is captured or requested before Record.
@MainActor @Observable
final class Recorder {
    enum State {
        case idle
        case starting
        case recording(since: Date)
        case finishing
    }

    struct RunningApp: Identifiable, Hashable {
        let id: String // bundle identifier
        let name: String
    }

    // Mic only uses AVCaptureSession, so it needs only the microphone permission,
    // never screen recording. App audio (with or without the mic) uses
    // ScreenCaptureKit. Both write through one fragmented AudioTrackWriter (LTR-81).
    private enum Capture {
        case microphone(AVCaptureSession, AudioTrackWriter)
        case app(SCStream, AudioTrackWriter)

        var writer: AudioTrackWriter {
            switch self {
            case .microphone(_, let writer), .app(_, let writer): writer
            }
        }
    }

    private static let silenceWarningDelay: TimeInterval = 10

    private(set) var state: State = .idle {
        // The Mac does not idle-sleep while a recording starts, runs or is saved (LTR-81).
        didSet {
            if case .idle = state {
                keepAwake.release()
                displayAwake.release()
            } else {
                keepAwake.hold()
            }
        }
    }
    @ObservationIgnored private let keepAwake = KeepAwake(reason: "Recording")
    // App audio (ScreenCaptureKit) also keeps the display awake: an idle screen lock
    // ends the capture. Microphone only lets the display sleep.
    @ObservationIgnored private let displayAwake = KeepAwake(reason: "Recording app audio", keepsDisplayAwake: true)
    // Why the last recording ended early; what was captured was still saved (LTR-81).
    private(set) var interruption: String?
    private(set) var apps: [RunningApp] = []
    var selectedAppID: String?
    var includesMicrophone = true
    private(set) var error: String?
    private(set) var silenceWarning: String?
    // A finalized recording still in staging because it could not be saved
    // to the output folder. Closing the window and quitting stay blocked until
    // it is saved (RecordingCloseGuard); it is not recovered after a crash.
    private(set) var unsavedRecording: URL?
    // The audio file the last save moved into the output folder.
    private(set) var lastSavedAudio: URL?
    // The staging folder of a capture whose finalization failed and that still
    // holds data. Nothing in it is validated or saved; it only keeps closing the
    // window and quitting from forgetting it unasked (`acknowledgeFailure`).
    private(set) var failedStaging: URL?
    // Whether a save hands the file on (`onSaved`). Quitting saves the audio
    // only: nothing is queued that the session-only queue could not finish.
    private var handOff = true
    // What the current or last recording captures, for example "Safari + Microphone".
    private(set) var recordingLabel = ""
    // The current or last recording's sources, for the live waveform's lines and legend (LTR-98).
    private(set) var recordingAppName: String?
    private(set) var recordingIncludesMicrophone = false

    private var capture: Capture?
    // Bumped by every Record and by cancel(), so an in-flight start or a late
    // callback of an earlier capture can tell it is stale.
    private var session = 0
    private var stagingDirectory: URL?

    // Numbered bookmarks of the current recording (LTR-36). Clock A (LTR-78): the
    // capturing stream's synchronization clock at the action minus the writer's
    // session start (the first accepted sample's timestamp).
    private(set) var bookmarks: BookmarksFile?
    // The last mark's confirmation ("Bookmark 3 · 00:12:04"), until the next Record.
    private(set) var lastBookmark: RecordingBookmark?
    private var sessionStart: CMTime?
    @ObservationIgnored private var markClock: CMClock?
    // bookmarks.json is written here, never on the capture queue or the main thread.
    @ObservationIgnored private let bookmarkQueue = DispatchQueue(label: "nl.wavesweb.LocalTranscriber.bookmarks")
    private static let bookmarkLog = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "bookmarks")

    // Mark is available only while recording, once the session start and the clock are known.
    var canMark: Bool {
        if case .recording = state, sessionStart != nil, markClock != nil { return true }
        return false
    }
    private var baseName = ""
    private var lastSoundAt: Date?
    private var silenceTask: Task<Void, Never>?
    private var destination: OutputDestination?
    private var onSaved: (URL, Date) -> Void = { _, _ in }
    // When the capture began: the recording's creation time.
    private var startedAt = Date.now

    var isIdle: Bool {
        if case .idle = state { return true }
        return false
    }

    // Why closing the window or quitting would lose a recording, if it would.
    enum Protection {
        case starting, recording, finishing, unsaved, failed
    }

    var protection: Protection? {
        switch state {
        case .starting: .starting
        case .recording: .recording
        case .finishing: .finishing
        case .idle: unsavedRecording != nil ? .unsaved : failedStaging != nil ? .failed : nil
        }
    }

    // The loudest level (0...1) per source since the last call; silence when nothing is captured (LTR-98).
    func takeLevels() -> SourceLevels {
        capture?.writer.takeLevels() ?? SourceLevels()
    }

    var canRecord: Bool {
        isIdle && unsavedRecording == nil && (selectedAppID != nil || includesMicrophone)
    }

    private var selectedApp: RunningApp? {
        apps.first { $0.id == selectedAppID }
    }

    // NSWorkspace needs no permission, so the list can be shown before Record.
    func refreshApps() {
        var seen = Set<String>()
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap { app in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return RunningApp(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if selectedApp == nil {
            selectedAppID = nil
        }
    }

    func record(to destination: OutputDestination, onSaved: @escaping (URL, Date) -> Void) async {
        guard canRecord else { return }
        error = nil
        silenceWarning = nil
        interruption = nil
        lastBookmark = nil
        bookmarks = nil
        sessionStart = nil
        markClock = nil

        // A recording only starts with an output folder that accepts a file;
        // cancelling the panel starts nothing and creates nothing.
        destination.refresh()
        guard destination.isReady || destination.choose() else { return }
        do {
            try destination.checkWritable()
        } catch {
            self.error = "The output folder can’t be written to (\(error.localizedDescription)). Choose another folder."
            return
        }
        session += 1
        let id = session
        handOff = true
        lastSavedAudio = nil

        let app = selectedApp
        let withMicrophone = includesMicrophone
        recordingLabel = [app?.name, withMicrophone ? "Microphone" : nil]
            .compactMap { $0 }
            .joined(separator: " + ")
        recordingAppName = app?.name
        recordingIncludesMicrophone = withMicrophone
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        baseName = "Recording \(formatter.string(from: .now)) (\(recordingLabel))"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        state = .starting
        if app != nil { displayAwake.hold() }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalTranscriber-recording", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        // A capture that ends by itself goes through stop(), which finds the
        // failure the capture recorded and keeps the recording out of the queue.
        let onFailure: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, id == self.session else { return }
                await self.stop()
            }
        }
        // The writer reports the first accepted sample's timestamp: Mark becomes available.
        let onSessionStart: @Sendable (CMTime) -> Void = { [weak self] start in
            Task { @MainActor in
                guard let self, id == self.session else { return }
                self.sessionStart = start
            }
        }
        let started: Capture
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            if withMicrophone, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                throw RecorderError.microphoneDenied
            }
            guard id == session else { throw CancellationError() }
            if let app {
                started = try await startAppCapture(
                    of: app,
                    withMicrophone: withMicrophone,
                    in: staging,
                    session: id,
                    onFailure: onFailure,
                    onSessionStart: onSessionStart
                )
            } else {
                started = try await startMicrophoneCapture(in: staging, onFailure: onFailure, onSessionStart: onSessionStart)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            guard id == session else { return }
            state = .idle
            self.error = error.localizedDescription
            return
        }
        guard id == session else {
            // The window closed while this was starting.
            _ = try? await finalize(started)
            try? FileManager.default.removeItem(at: staging)
            return
        }

        capture = started
        self.destination = destination
        self.onSaved = onSaved
        stagingDirectory = staging
        let startedAt = Date.now
        self.startedAt = startedAt
        // Lets a recording left by a crash be recovered under its own name (RecordingRecovery).
        let recordingID = UUID()
        try? StagedRecording.write(StagedRecording.Info(baseName: baseName, startedAt: startedAt, recordingID: recordingID), in: staging)
        bookmarks = BookmarksFile(recordingID: recordingID)
        switch started {
        case .microphone(let session, _): markClock = session.synchronizationClock
        case .app(let stream, _): markClock = stream.synchronizationClock
        }
        lastSoundAt = nil
        state = .recording(since: startedAt)
        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.checkForSound(since: startedAt)
            }
        }
        // A failure before this point found nothing to stop.
        if started.writer.hasFailed {
            await stop()
        }
    }

    // A bookmark at this instant (⌘B or the Mark button, LTR-36). The clock is read
    // first; the file is rewritten off the main thread. Ignored unless this window's
    // recorder is recording with a known session start, so a late action after Stop
    // or from another window adds nothing.
    func addBookmark() {
        guard canMark, let clock = markClock, let start = sessionStart else { return }
        let now = CMClockGetTime(clock)
        let handledAt = ProcessInfo.processInfo.systemUptime
        let event = NSApp.currentEvent
        guard let file = bookmarks, let staging = stagingDirectory,
              let milliseconds = BookmarksFile.milliseconds(clockNow: CMTimeGetSeconds(now), sessionStart: CMTimeGetSeconds(start))
        else { return }
        let (updated, bookmark) = file.adding(milliseconds: milliseconds)
        bookmarks = updated
        lastBookmark = bookmark
        // Diagnostics: how long the key press or click took to reach this handler.
        let via = event?.type == .keyDown ? "key" : (event?.type == .leftMouseUp || event?.type == .leftMouseDown ? "click" : "other")
        let latency = event.map { (handledAt - $0.timestamp) * 1000 } ?? -1
        Self.bookmarkLog.info("bookmark \(bookmark.number, privacy: .public) at \(milliseconds, privacy: .public) ms via \(via, privacy: .public), event-to-handler \(String(format: "%.2f", latency), privacy: .public) ms")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: bookmark.label,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        let data = try? updated.encoded()
        let url = staging.appendingPathComponent(BookmarksFile.fileName)
        bookmarkQueue.async { if let data { try? data.write(to: url, options: .atomic) } }
    }

    // The marks on disk before the staged recording is filed: waits for pending
    // writes and writes the final list once more, so a failed live write cannot lose one.
    private func flushBookmarks(into staging: URL) throws {
        bookmarkQueue.sync {}
        guard let bookmarks, !bookmarks.bookmarks.isEmpty else { return }
        try bookmarks.encoded().write(to: staging.appendingPathComponent(BookmarksFile.fileName), options: .atomic)
    }

    // Explicit Stop, and the end of a capture that failed. Only a capture that
    // recorded no failure can come out of finalize() as a file.
    func stop() async {
        guard case .recording = state, let capture else { return }
        let id = session
        state = .finishing
        silenceTask?.cancel()
        silenceTask = nil
        silenceWarning = nil
        self.capture = nil

        do {
            let (file, interrupted) = try await finalize(capture)
            guard id == session else { return }
            // Only a file that opens as audio and has content goes any further.
            let audio = try AVAudioFile(forReading: file)
            guard audio.length > 0 else { throw RecorderError.noAudio }
            // A capture that ended with an error keeps what it wrote, under a name
            // that says it is incomplete (LTR-81).
            if let interrupted {
                baseName = StagedRecording.incompleteName(baseName)
                interruption = "The recording stopped early: \(interrupted.localizedDescription) The audio captured until then is saved as “\(baseName)”."
            }
            unsavedRecording = file
        } catch {
            guard id == session else { return }
            // The staged files are left alone, never enqueued.
            self.error = "Recording failed and wasn’t queued: \(error.localizedDescription)"
            if let staging = stagingDirectory, Self.hasData(in: staging) {
                failedStaging = staging
                self.error?.append(" Part of the recording may remain in \(staging.path).")
            }
        }
        state = .idle
        if unsavedRecording == nil {
            release()
        } else {
            saveUnsavedRecording()
        }
    }

    // Stops, saves and, with `handOff`, queues the recording for the guard that
    // protects closing and quitting. Waits for a start or a finish in progress
    // rather than cancelling it. Returns the saved audio only after the file is
    // seen in the output folder; nil means nothing was saved and the window must
    // stay (the error or the "Choose Folder and Save Recording…" button shows why).
    func stopAndSave(handOff: Bool) async -> URL? {
        self.handOff = handOff
        while true {
            switch state {
            case .starting, .finishing: try? await Task.sleep(for: .milliseconds(100)); continue
            case .recording: await stop()
            case .idle: if unsavedRecording != nil { saveUnsavedRecording() }
            }
            break
        }
        guard unsavedRecording == nil, let saved = lastSavedAudio,
              let size = try? saved.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return nil }
        return saved
    }

    // The owning window closed: stop capturing now and make sure an in-flight
    // start or a late callback changes nothing. Anything captured stays in
    // staging and is not saved or queued.
    func cancel() {
        session += 1
        silenceTask?.cancel()
        silenceTask = nil
        if let capture {
            self.capture = nil
            // With the window gone there is nowhere to show an error.
            Task { _ = try? await finalize(capture) }
        }
        state = .idle
        release()
    }

    // The user chose to close or quit knowing the failed capture stays in staging.
    func acknowledgeFailure() {
        failedStaging = nil
    }

    private static func hasData(in directory: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.contains { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
    }

    // Drops what only a pending recording needs.
    private func release() {
        destination = nil
        onSaved = { _, _ in }
    }

    // Saves the staged recording into the output folder, then hands it on.
    // If the folder is unavailable it stays in staging and nothing is enqueued.
    func saveUnsavedRecording() {
        guard let file = unsavedRecording, let destination else { return }
        destination.refresh()
        do {
            guard destination.isReady else { throw OutputError.notConfigured }
            do {
                try flushBookmarks(into: file.deletingLastPathComponent())
            } catch {
                interruption = [interruption, "The bookmarks couldn’t be written (\(error.localizedDescription)); the audio is saved without them."].compactMap { $0 }.joined(separator: " ")
            }
            let saved = try destination.saveRecording(file, baseName: baseName, startedAt: startedAt)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            unsavedRecording = nil
            lastSavedAudio = saved
            error = nil
            if handOff { onSaved(saved, startedAt) }
            release()
        } catch OutputError.notConfigured {
            self.error = "The output folder is unavailable. The recording wasn’t saved or queued. Closing the window and quitting stay blocked until it is saved."
        } catch {
            self.error = "The recording couldn’t be saved to the output folder (\(error.localizedDescription)). It wasn’t queued. Closing the window and quitting stay blocked until it is saved."
        }
    }

    func chooseFolderAndSave(handOff: Bool = true) {
        guard let destination, destination.choose() else { return }
        self.handOff = handOff
        saveUnsavedRecording()
    }

    // Microphone permission only (AVCaptureDevice.requestAccess ran before this):
    // the default input through AVCaptureSession, never ScreenCaptureKit.
    private func startMicrophoneCapture(
        in staging: URL,
        onFailure: @escaping @Sendable () -> Void,
        onSessionStart: @escaping @Sendable (CMTime) -> Void
    ) async throws -> Capture {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw RecorderError.microphoneDidNotStart }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let writer = try AudioTrackWriter(
            url: staging.appendingPathComponent(StagedRecording.captureName),
            // 96 kbps, as the AVAudioRecorder this replaces used.
            tracks: [(.microphone, 1, 96_000)],
            onFailure: onFailure
        )
        writer.onSessionStart = onSessionStart
        let session = AVCaptureSession()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecorderError.microphoneDidNotStart }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(writer, queue: writer.queue)
        writer.watch(session, device: device)
        // startRunning blocks until the device runs; keep it off the main thread.
        await Self.offMain { session.startRunning() }
        guard session.isRunning else { throw RecorderError.microphoneDidNotStart }
        return .microphone(session, writer)
    }

    nonisolated private static func offMain(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                work()
                continuation.resume()
            }
        }
    }

    private func startAppCapture(
        of app: RunningApp,
        withMicrophone: Bool,
        in staging: URL,
        session id: Int,
        onFailure: @escaping @Sendable () -> Void,
        onSessionStart: @escaping @Sendable (CMTime) -> Void
    ) async throws -> Capture {
        // This is the call that asks for the screen-recording permission.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw RecorderError.screenCaptureDenied
        }
        // The window may have closed during the lookup: create no capture.
        guard id == session else { throw CancellationError() }
        // Helper apps such as "<bundle id>.helper" belong to the selected app.
        let targets = content.applications.filter {
            $0.bundleIdentifier == app.id || $0.bundleIdentifier.hasPrefix(app.id + ".")
        }
        guard !targets.isEmpty else { throw RecorderError.appNotCapturable(app.name) }
        guard let display = content.displays.first else { throw RecorderError.noDisplay }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = withMicrophone
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        // Audio only: no screen output is added, so no frame is delivered or
        // written. The smallest, slowest video keeps the unused path cheap.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let writer = try AudioTrackWriter(
            url: staging.appendingPathComponent(StagedRecording.captureName),
            tracks: withMicrophone ? [(.app, 2, 128_000), (.microphone, 1, 64_000)] : [(.app, 2, 128_000)],
            onFailure: onFailure
        )
        writer.onSessionStart = onSessionStart
        let stream = SCStream(
            filter: SCContentFilter(display: display, including: targets, exceptingWindows: []),
            configuration: configuration,
            delegate: writer
        )
        try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue)
        if withMicrophone {
            try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue)
        }
        do {
            try await stream.startCapture()
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw RecorderError.screenCaptureDenied
        }
        return .app(stream, writer)
    }

    // Returns the single staged M4A, and the error that ended the capture early, if
    // any: what was written up to then is still finalized and converted (LTR-81).
    // The capture stays in staging when the conversion fails (recovered at launch).
    private func finalize(_ capture: Capture) async throws -> (file: URL, interruption: Error?) {
        switch capture {
        case .microphone(let session, _):
            await Self.offMain { session.stopRunning() }
        case .app(let stream, let writer):
            do {
                try await stream.stopCapture()
            } catch let error as SCStreamError where error.code == .attemptToStopStreamState {
                // Already stopped by the stream failure the writer recorded.
            } catch {
                writer.fail(error)
            }
        }
        let (captured, interruption) = try await capture.writer.finish()
        let file = captured.deletingLastPathComponent().appendingPathComponent(StagedRecording.recordingName)
        do {
            try await Self.makeM4A(from: captured, to: file)
        } catch {
            throw interruption ?? error
        }
        try? FileManager.default.removeItem(at: captured)
        return (file, interruption)
    }

    // The capture as one M4A: a single track (microphone, or app audio alone) is
    // copied without re-encoding; app audio and microphone are mixed into one track.
    // Also used to recover a capture left in staging (RecordingRecovery).
    nonisolated static func makeM4A(from capture: URL, to file: URL) async throws {
        let asset = AVURLAsset(url: capture)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw RecorderError.noAudio }
        let preset = tracks.count == 1 ? AVAssetExportPresetPassthrough : AVAssetExportPresetAppleM4A
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { throw RecorderError.exportFailed }
        try? FileManager.default.removeItem(at: file)
        try await export.export(to: file, as: .m4a)
    }

    // Silence is only reported as silence: it can be a quiet app, a muted
    // microphone or a capture problem, and none of these proves a denial.
    private func checkForSound(since startedAt: Date) {
        guard let capture else { return }
        if let date = capture.writer.lastSoundAt { lastSoundAt = date }
        let silentFor = Date.now.timeIntervalSince(lastSoundAt ?? startedAt)
        silenceWarning = silentFor >= Self.silenceWarningDelay
            ? "No sound from \(recordingLabel) for \(Int(silentFor)) seconds. Recording continues; check that \(recordingLabel) is playing sound."
            : nil
    }
}

// Receives ScreenCaptureKit audio and microphone samples on its own queue and
// writes each source as its own AAC track of one staging movie. The movie is
// fragmented every 10 s (LTR-81): after a crash or force-quit it stays readable up
// to the last fragment, where an unfragmented movie had no index at all (LTR-34).
nonisolated final class AudioTrackWriter: NSObject, SCStreamOutput, SCStreamDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Track: Hashable { case app, microphone }

    static let fragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

    let queue = DispatchQueue(label: "nl.wavesweb.LocalTranscriber.recording")
    private let writer: AVAssetWriter
    private let inputs: [Track: AVAssetWriterInput]
    private let onFailure: @Sendable () -> Void
    // Called once, on `queue`, with the first accepted sample's timestamp (the
    // session start that bookmarks are measured from). Set before capture starts.
    var onSessionStart: (@Sendable (CMTime) -> Void)?
    // Touched only on `queue`.
    private var isStarted = false
    private var isFinishing = false
    private var failure: Error?
    private var lastSound: Date?
    private var observers: [NSObjectProtocol] = []
    // The loudest level per source since the UI last read it (LTR-98). A lock, not
    // `queue`, so the UI never waits behind an append.
    private let pendingLevels = Mutex(SourceLevels())

    // Tracks in file order, with their channel counts and AAC bit rates.
    init(url: URL, tracks: [(Track, Int, Int)], onFailure: @escaping @Sendable () -> Void) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = Self.fragmentInterval
        var inputs: [Track: AVAssetWriterInput] = [:]
        for (track, channels, bitRate) in tracks {
            let input = Self.makeInput(channels: channels, bitRate: bitRate)
            writer.add(input)
            inputs[track] = input
        }
        self.inputs = inputs
        self.onFailure = onFailure
    }

    var lastSoundAt: Date? { queue.sync { lastSound } }
    var hasFailed: Bool { queue.sync { failure != nil } }

    func takeLevels() -> SourceLevels {
        pendingLevels.withLock { $0.take() }
    }

    // Records the first failure; the recording then ends early and is saved as
    // incomplete with what was written.
    func fail(_ error: Error) {
        queue.async { [self] in latch(error) }
    }

    private func latch(_ error: Error) {
        guard failure == nil, !isFinishing else { return }
        failure = error
        onFailure()
    }

    // A microphone that errors or disconnects ends the recording like a stream error.
    func watch(_ session: AVCaptureSession, device: AVCaptureDevice) {
        let center = NotificationCenter.default
        let tokens = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                self?.fail((note.userInfo?[AVCaptureSessionErrorKey] as? Error) ?? RecorderError.microphoneFailed)
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                self?.fail(RecorderError.microphoneDisconnected)
            },
        ]
        queue.sync { observers += tokens }
    }

    private static func makeInput(channels: Int, bitRate: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .audio: append(sampleBuffer, to: .app)
        case .microphone: append(sampleBuffer, to: .microphone)
        default: return
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        append(sampleBuffer, to: .microphone)
    }

    private func append(_ sampleBuffer: CMSampleBuffer, to track: Track) {
        guard !isFinishing, failure == nil, sampleBuffer.isValid, let input = inputs[track] else { return }
        if !isStarted {
            guard writer.startWriting() else { return latch(writer.error ?? RecorderError.writeFailed) }
            writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
            isStarted = true
            onSessionStart?(sampleBuffer.presentationTimeStamp)
        }
        // A sample that is not written leaves a gap: the recording ends here, incomplete.
        guard input.isReadyForMoreMediaData, input.append(sampleBuffer) else {
            return latch(writer.error ?? RecorderError.writeFailed)
        }
        if Self.containsSound(sampleBuffer) {
            lastSound = .now
        }
        if let level = Self.level(of: sampleBuffer) {
            pendingLevels.withLock { $0.record(level, fromMicrophone: track == .microphone) }
        }
    }

    // One normalized RMS level from the samples already received: 32-bit float or
    // 16-bit integer PCM, any channel layout. Other formats are not metered.
    private static func level(of sampleBuffer: CMSampleBuffer) -> Float? {
        guard let format = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM else { return nil }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard isFloat ? format.mBitsPerChannel == 32 : format.mBitsPerChannel == 16 else { return nil }
        return try? sampleBuffer.withAudioBufferList { buffers, _ in
            var sum: Float = 0
            var count = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                if isFloat {
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
                    for sample in samples { sum += sample * sample }
                    count += samples.count
                } else {
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(buffer.mDataByteSize) / 2)
                    for sample in samples { let value = Float(sample) / 32_768; sum += value * value }
                    count += samples.count
                }
            }
            return LiveLevel.normalized(rms: LiveLevel.rms(sumOfSquares: sum, count: count))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail(error)
    }

    // Digital silence is all-zero samples whatever the sample format.
    private static func containsSound(_ sampleBuffer: CMSampleBuffer) -> Bool {
        (try? sampleBuffer.withAudioBufferList { buffers, _ in
            buffers.contains { buffer in
                guard let data = buffer.mData else { return false }
                return UnsafeRawBufferPointer(start: data, count: Int(buffer.mDataByteSize)).contains { $0 != 0 }
            }
        }) ?? false
    }

    // Finalizes the movie and returns it with the failure that ended the capture,
    // if any. Throws only when nothing was ever written.
    func finish() async throws -> (url: URL, failure: Error?) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                isFinishing = true
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = []
                guard isStarted else {
                    continuation.resume(throwing: failure ?? writer.error ?? RecorderError.noAudio)
                    return
                }
                guard writer.status == .writing else {
                    // The writer itself failed: the fragments already in the file remain.
                    continuation.resume(returning: (writer.outputURL, failure ?? writer.error ?? RecorderError.writeFailed))
                    return
                }
                for input in inputs.values {
                    input.markAsFinished()
                }
                writer.finishWriting { [self] in
                    queue.async { [self] in
                        let unfinished: Error? = writer.status == .completed ? nil : (writer.error ?? RecorderError.writeFailed)
                        continuation.resume(returning: (writer.outputURL, failure ?? unfinished))
                    }
                }
            }
        }
    }
}

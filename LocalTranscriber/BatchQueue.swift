import Foundation
import Observation
import os

struct MediaInfo {
    let type: String
    let duration: String
    let fileSize: String
}

@MainActor @Observable
final class TranscriptionJob: Identifiable {
    enum State {
        case waiting
        case downloading
        case transcribing(TranscriptionPhase?)
        case complete(Transcript, processingDuration: Duration)
        // The stage that failed (acquire, prepare, transcribe) and the reason.
        case failed(JobStage, String)
        // Stopped by the user (LTR-81): nothing was saved; Retry starts again.
        case cancelled
    }

    let id = UUID()
    let source: JobSource
    // Chosen for this input before it became a job (LTR-72); never changes.
    let locale: Locale
    // The preference read when it was enqueued (LTR-82); never changes.
    let engine: TranscriptionEngine
    var mediaInfo: MediaInfo?
    // Set once a YouTube source has been resolved and downloaded.
    var metadata: SourceMetadata?
    var state: State = .waiting
    // Cancel was chosen and the engine is stopping (shown as "Cancelling…").
    var cancelRequested = false
    var savedTranscriptURL: URL?
    // Set when transcription succeeded but the automatic save did not.
    var saveError: String?
    // Set when the Markdown was saved but its timing sidecar was not. The job
    // and the Markdown are unaffected; this is only a notice.
    var sidecarWarning: String?
    // Whether the automatic save used the source-package presentation. Fixed
    // when the save is attempted, so later changes to the preference cannot
    // change what Copy or the manual Save writes for this job.
    var exportedAsPackage = false
    // Whether that Markdown starts with YAML frontmatter (LTR-37), fixed at the
    // same moment for the same reason.
    var exportedWithFrontmatter = false
    // Set for a recording: the entry folder that already holds its audio, and
    // when the recording started (the entry's creation time).
    var recording: (folder: URL, startedAt: Date)?
    // When processing began (elapsed time is shown from this).
    var startedAt: Date?
    // How far into the audio the recognizer has delivered results (nil until the
    // first result). Coverage of the audio only: no estimate of the work left.
    var progress: RecognitionProgress?
    // The window whose language choice made this job; that window opens the
    // transcript when the request settles (ReviewAutoOpen).
    var requester: UUID?

    init(source: JobSource, locale: Locale, engine: TranscriptionEngine) {
        self.source = source
        self.locale = locale
        self.engine = engine
    }

    var displayName: String {
        switch source {
        case .file(let url): url.lastPathComponent
        case .youtube(let videoID, _): metadata?.title ?? "YouTube · \(videoID)"
        }
    }

    // The entry folder's name: the media file's name, or a video's title.
    func entryName(mediaURL: URL) -> String {
        if case .youtube = source, let title = metadata?.title, !title.isEmpty { return title }
        return mediaURL.deletingPathExtension().lastPathComponent
    }

    // When the entry was created: the recording's start, a video's acquisition,
    // or, for an imported file, now (the save).
    var createdAt: Date {
        if let recording { return recording.startedAt }
        if case .youtube = source, let acquired = metadata?.acquiredAt { return acquired }
        return .now
    }

    var isWaiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    // The state as the job rules see it (JobStatus, tested).
    var status: JobStatus {
        switch state {
        case .waiting: .waiting
        case .downloading, .transcribing: .running
        case .complete: .complete
        case .failed: .failed
        case .cancelled: .cancelled
        }
    }

    // Failed, cancelled or finished: it stays only while something is left to do.
    var isSettled: Bool { status.isSettled }

    // The one place that decides how this job's transcript is presented:
    // automatic save, manual Save and Copy all use it.
    func markdown(for transcript: Transcript) -> String {
        let body = TranscriptMarkdownRenderer.render(transcript, source: exportedAsPackage ? metadata : nil)
        guard exportedWithFrontmatter else { return body }
        return TranscriptMarkdownRenderer.frontmatter(for: transcript, video: metadata, recorded: recording?.startedAt) + body
    }

    var canRetry: Bool { status.canRetry }
}

// The app's transcription work. Inputs wait in `pending`, in order, until the user
// chooses each one's language; then they become jobs, which run one at a time in
// order. A job leaves when it has been saved (or when the user dismisses a waiting,
// failed or unsaved one). Owned by the app (MyApp), shared by every window.
@MainActor @Observable
final class BatchQueue {
    private(set) var jobs: [TranscriptionJob] = []
    private(set) var pending: [PendingInput] = []
    // The last job whose transcript was saved automatically.
    private(set) var lastSaved: TranscriptionJob?
    // Most recently chosen first, at most three (RecentChoices), for the language menu.
    // Remembered, never preselected; changed only when a language starts a job.
    // A longer list saved by an earlier build is cut to the limit.
    private(set) var recentLanguages: [TranscriptionLanguage] = Array(
        (UserDefaults.standard.stringArray(forKey: BatchQueue.recentLanguagesKey) ?? [])
            .compactMap(TranscriptionLanguage.init).prefix(RecentChoices.limit))
    static let recentLanguagesKey = "recentLanguages"
    // Recordings removed from `pending` this session; the library does not offer them
    // again until the next launch.
    private var removedRecordings: Set<String> = []
    // UserDefaults key of the "save YouTube links as source packages" mode.
    static let sourcePackageModeKey = "sourcePackageMode"
    // UserDefaults key of the "add YAML frontmatter" setting (LTR-37).
    static let frontmatterKey = "markdownFrontmatter"

    let destination: OutputDestination

    init(destination: OutputDestination) {
        self.destination = destination
        // The one answer to whether the Whisper model may be removed (LTR-76).
        WhisperModelStore.shared.jobsNeedModel = { [weak self] in
            self?.jobs.contains { $0.engine == .whisper && !$0.isSettled } ?? false
        }
    }
    private var isRunning = false {
        // The Mac does not idle-sleep while the queue works (LTR-81).
        didSet { isRunning ? keepAwake.hold() : keepAwake.release() }
    }
    @ObservationIgnored private let keepAwake = KeepAwake(reason: "Transcribing")
    // The job being processed and its task, so Cancel can stop it.
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?
    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "progress")

    var isProcessing: Bool { isRunning }
    // Nothing is pending, waiting or running; jobs that need attention may remain.
    var isQuiet: Bool { pending.isEmpty && jobs.allSatisfy(\.isSettled) }

    func stage(_ source: JobSource, recording: (folder: URL, startedAt: Date)? = nil) {
        pending.append(PendingInput(source: source, recording: recording))
    }

    // Recordings the library lists without a transcript (after a quit, for example)
    // wait for their language again, unless they are already here, were removed this
    // session, or have been transcribed since that scan.
    func offer(_ recordings: [UntranscribedRecording]) {
        let known = Set((pending.compactMap(\.recording) + jobs.compactMap(\.recording)).map(\.folder.libraryKey))
        for recording in recordings {
            let key = recording.folder.libraryKey
            let transcript = recording.folder.appendingPathComponent(recording.folder.lastPathComponent + ".md")
            guard !known.contains(key), !removedRecordings.contains(key),
                  !FileManager.default.fileExists(atPath: transcript.path) else { continue }
            stage(.file(recording.audio), recording: (recording.folder, recording.createdAt ?? .now))
        }
    }

    // Forgets a pending input. Its media is not touched.
    func discard(_ input: PendingInput) {
        pending.removeAll { $0.id == input.id }
        if let recording = input.recording { removedRecordings.insert(recording.folder.libraryKey) }
    }

    // Turns a pending input into a job with the language chosen for it and the engine
    // preference read now. It starts at once, or after the jobs before it. Nil, with
    // nothing changed, if the input is no longer pending or Whisper lacks its model.
    func start(_ input: PendingInput, language: TranscriptionLanguage, requester: UUID) -> TranscriptionJob? {
        guard let (queued, engine) = pending.admit(input.id, whisperInstalled: WhisperModelStore.shared.verifyInstalled())
        else { return nil }
        recentLanguages = RecentChoices.choosing(language, in: recentLanguages)
        UserDefaults.standard.set(recentLanguages.map(\.rawValue), forKey: Self.recentLanguagesKey)
        let job = TranscriptionJob(source: queued.source, locale: language.locale, engine: engine)
        job.recording = queued.recording
        job.requester = requester
        jobs.append(job)
        startRunner()
        return job
    }

    // Removes a job that has not started, failed, or whose transcript was not saved
    // (the caller asks first: the unsaved transcript is lost). A running job cannot be dismissed.
    func dismiss(_ job: TranscriptionJob) {
        guard job.status.canDismiss else { return }
        jobs.removeAll { $0.id == job.id }
    }

    // Stops the running job (LTR-81). The engine is cancelled, nothing is saved, no
    // partial transcript is kept, and the job becomes Cancelled; the next job starts.
    func cancel(_ job: TranscriptionJob) {
        guard job.status.canCancel, let current, current.id == job.id else { return }
        job.cancelRequested = true
        current.task.cancel()
    }

    // Returns one Failed or Cancelled job to Waiting. Complete jobs are never touched, so
    // a retry cannot repeat finished work. The caller starts the queue.
    func retry(_ job: TranscriptionJob) {
        guard job.canRetry else { return }
        job.metadata = nil
        job.saveError = nil
        job.sidecarWarning = nil
        job.exportedAsPackage = false
        job.exportedWithFrontmatter = false
        job.startedAt = nil
        job.progress = nil
        job.cancelRequested = false
        job.state = .waiting
        startRunner()
    }

    private func startRunner() {
        guard !isRunning, jobs.contains(where: \.isWaiting) else { return }
        isRunning = true
        Task { await run() }
    }

    // `isRunning` is cleared with no suspension point after the last check.
    private func run() async {
        while let job = jobs.first(where: \.isWaiting) {
            let task = Task { await process(job) }
            current = (job.id, task)
            await task.value
            current = nil
        }
        isRunning = false
    }

    private func process(_ job: TranscriptionJob) async {
        job.startedAt = .now
        job.progress = nil
        switch job.source {
        case .file(let url):
            await transcribeAndSave(job, mediaURL: url)
        case .youtube(let videoID, let url):
            // Resolved and downloaded only now, at job start.
            job.state = .downloading
            let acquired: AcquiredAudio
            do {
                acquired = try await YouTubeAcquirer.acquire(videoID: videoID, url: url)
            } catch {
                job.state = Task.isCancelled ? .cancelled : .failed(.acquire, error.localizedDescription)
                return
            }
            defer { try? FileManager.default.removeItem(at: acquired.directory) }
            job.metadata = acquired.metadata
            await transcribeAndSave(job, mediaURL: acquired.audioURL)
        }
    }

    private func transcribeAndSave(_ job: TranscriptionJob, mediaURL: URL) async {
        let clock = ContinuousClock()
        let startedAt = clock.now
        let locale = job.locale
        job.state = .transcribing(nil)

        // This job's own engine; never the other one as a fallback.
        let transcribe = job.engine.transcriber(
            appleSpeech: TranscriptionService.transcribe, whisper: WhisperTranscriptionService.transcribe)

        do {
            try Task.checkCancellation()
            let transcript = try await transcribe(
                mediaURL,
                locale,
                { job.state = .transcribing($0) },
                { position, total in
                    // Late or overlapping results never move the position back.
                    if job.progress == nil {
                        job.progress = RecognitionProgress(position: position, total: total)
                    } else {
                        job.progress?.report(position: position, total: total)
                    }
                    Self.log.info("recognized \(position, format: .fixed(precision: 1)) of \(total, format: .fixed(precision: 1)) s")
                }
            )
            // Cancelled while the transcript was arriving: discard it, save nothing.
            try Task.checkCancellation()
            job.state = .complete(transcript, processingDuration: startedAt.duration(to: clock.now))
            save(transcript, for: job, mediaURL: mediaURL)
            if job.savedTranscriptURL != nil { lastSaved = job }
            // Saved without a warning: nothing is left to do, the slot is free. The
            // new transcript reaches every window's library by notification.
            if job.saveError == nil, job.sidecarWarning == nil {
                jobs.removeAll { $0.id == job.id }
            }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        } catch {
            switch RunEnd.of(taskCancelled: Task.isCancelled, threw: true) {
            case .cancelled:
                job.state = .cancelled
            default:
                var phase: TranscriptionPhase?
                if case .transcribing(let current) = job.state { phase = current }
                job.state = .failed(TranscriptionPhase.failureStage(phase), error.localizedDescription)
            }
        }
    }

    // A failed save never fails the job: it stays Complete with its transcript
    // in memory, and the error is recorded for the manual Save fallback.
    private func save(_ transcript: Transcript, for job: TranscriptionJob, mediaURL: URL) {
        // Decided before the write, so it is also set when the write fails.
        var package: SourceMetadata?
        if UserDefaults.standard.bool(forKey: Self.sourcePackageModeKey),
           case .youtube = job.source,
           let metadata = job.metadata {
            package = metadata
        }
        job.exportedAsPackage = package != nil
        job.exportedWithFrontmatter = UserDefaults.standard.bool(forKey: Self.frontmatterKey)

        job.sidecarWarning = nil
        var metadataWarning: String?

        do {
            let saved = try TranscriptSidecar.saveWithSidecar(
                transcript,
                markdown: job.markdown(for: transcript),
                writeMarkdown: { markdown in
                    // One folder per job, named after the media (or the video's
                    // title). A source package also keeps the audio, copied out of
                    // the temporary directory before the caller removes it.
                    let written = try destination.writeEntry(
                        baseName: job.entryName(mediaURL: mediaURL),
                        existingFolder: job.recording?.folder,
                        markdown: markdown,
                        createdAt: job.createdAt,
                        audio: package == nil ? nil : mediaURL,
                        manifest: try package.map {
                            try SourcePackageManifest(
                                metadata: $0, transcriptionLocale: transcript.localeIdentifier
                            ).encoded()
                        }
                    )
                    metadataWarning = written.metadataWarning
                    job.savedTranscriptURL = written.markdown
                    return written.markdown
                },
                // The sidecar goes next to the file actually written.
                writeSidecar: { try destination.writeSidecar($0, besides: $1) }
            )
            job.saveError = nil
            job.sidecarWarning = [saved.sidecarWarning, metadataWarning].compactMap { $0 }.joined(separator: "\n")
            if job.sidecarWarning?.isEmpty == true { job.sidecarWarning = nil }
        } catch {
            job.saveError = error.localizedDescription
        }
    }
}

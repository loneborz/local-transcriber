import AppKit
import AVFoundation
import os

// Recordings a crash, a force-quit or an abandoned failure left in the app's
// staging (LTR-81). The folders are listed at launch, before any window can start
// a recording, and handled once the app has finished launching: playable audio is
// saved into the output folder as "<name> (recovered, incomplete)", where the
// library lists it as a recording without a transcript and asks for its language
// (LTR-72). Nothing with data is deleted unless it was saved or the user moves it
// to the Trash. With no output folder ready, everything stays for a later launch.
@MainActor
enum RecordingRecovery {
    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "recovery")
    private static var leftovers: [URL] = []

    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LocalTranscriber-recording", isDirectory: true)
    }

    // At launch, before any window exists.
    static func collectLeftovers() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        leftovers = folders
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func run(destination: OutputDestination) async {
        let folders = leftovers
        leftovers = []
        guard !folders.isEmpty else { return }
        destination.refresh()
        guard destination.isReady else {
            log.info("recovery: \(folders.count, privacy: .public) staged recording(s) kept; no output folder ready")
            return
        }
        var recovered: [URL] = []
        var unrecoverable: [URL] = []
        for folder in folders {
            guard hasAudioData(folder) else {
                // Only an empty folder or the name file: nothing to lose.
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            do {
                if let saved = try await recover(folder, destination: destination) {
                    recovered.append(saved)
                } else {
                    unrecoverable.append(folder)
                }
            } catch {
                log.error("recovery: \(folder.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                unrecoverable.append(folder)
            }
        }
        log.info("recovery: recovered \(recovered.count, privacy: .public), unrecoverable \(unrecoverable.count, privacy: .public)")
        if !recovered.isEmpty {
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        }
        report(recovered: recovered, unrecoverable: unrecoverable)
    }

    // The saved audio, or nil when the folder holds no playable audio.
    private static func recover(_ folder: URL, destination: OutputDestination) async throws -> URL? {
        let capture = folder.appendingPathComponent(StagedRecording.captureName)
        let recording = folder.appendingPathComponent(StagedRecording.recordingName)
        let source = StagedRecording.source(
            captureSeconds: await playableSeconds(capture),
            recordingSeconds: await playableSeconds(recording))
        let audio: URL
        switch source {
        case .none:
            return nil
        case .recording:
            audio = recording
        case .capture:
            audio = folder.appendingPathComponent("recovered.m4a")
            try await Recorder.makeM4A(from: capture, to: audio)
            guard await playableSeconds(audio) != nil else { return nil }
        }
        let info = StagedRecording.readInfo(in: folder)
        let startedAt = info?.startedAt
            ?? (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            ?? .now
        let saved = try destination.saveRecording(
            audio, baseName: StagedRecording.recoveredName(info: info, fallbackDate: startedAt), startedAt: startedAt)
        // Saved in the output folder: the staging copy has done its job, as after a normal Stop.
        try? FileManager.default.removeItem(at: folder)
        return saved
    }

    private static func hasAudioData(_ folder: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.contains {
            $0.lastPathComponent != StagedRecording.infoName
                && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
    }

    // Seconds of audio AVFoundation can play and decode, or nil.
    nonisolated private static func playableSeconds(_ url: URL) async -> Double? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let (duration, playable) = try? await AVURLAsset(url: url).load(.duration, .isPlayable), playable,
              let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private static func report(recovered: [URL], unrecoverable: [URL]) {
        if !recovered.isEmpty {
            let names = recovered.map { "“\($0.deletingPathExtension().lastPathComponent)”" }.joined(separator: ", ")
            let alert = NSAlert()
            alert.messageText = recovered.count == 1 ? "A recording was recovered" : "\(recovered.count) recordings were recovered"
            alert.informativeText = "Local Transcriber ended while recording. What was captured is saved in your library as \(names), marked incomplete: the last seconds may be missing. Choose its language to transcribe it."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting(recovered)
            }
        }
        if !unrecoverable.isEmpty {
            let alert = NSAlert()
            alert.messageText = "A recording couldn’t be recovered"
            alert.informativeText = "An earlier recording left files that hold no playable audio, in \(root.path). They stay there until you remove them."
            alert.addButton(withTitle: "Keep")
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "Move to Trash")
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                NSWorkspace.shared.activateFileViewerSelecting(unrecoverable)
            case .alertThirdButtonReturn:
                for folder in unrecoverable { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
            default:
                break
            }
        }
    }
}

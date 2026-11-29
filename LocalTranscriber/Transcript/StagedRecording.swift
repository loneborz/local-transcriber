import Foundation

// A recording's app-local staging folder, `<container tmp>/LocalTranscriber-recording/<uuid>/`
// (LTR-81). During capture it holds `capture.mov` (fragmented, so it stays readable
// up to the last fragment after a crash) and `recording.json`; at Stop the capture
// becomes `recording.m4a`, which is saved into the output folder. A folder still
// here at launch was left by a crash, a force-quit or a failed save.
nonisolated enum StagedRecording {
    static let captureName = "capture.mov"
    static let recordingName = "recording.m4a"
    static let infoName = "recording.json"

    // What the recording was called and when it started, written when capture
    // begins, so a recovered recording keeps its name and date.
    struct Info: Codable, Equatable, Sendable {
        var schemaVersion = 1
        var baseName: String
        var startedAt: Date
        // The recording's identity, also written into bookmarks.json (LTR-36).
        // Optional so files written before LTR-36 still read.
        var recordingID: UUID?
    }

    static func write(_ info: Info, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(info).write(to: folder.appendingPathComponent(infoName))
    }

    // Nil when missing or unreadable; recovery then falls back to a generic name.
    static func readInfo(in folder: URL) -> Info? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(infoName)),
              let info = try? decoder.decode(Info.self, from: data), info.schemaVersion == 1 else { return nil }
        return info
    }

    // Which file a leftover folder is recovered from, given the playable duration
    // of each (nil: missing or not playable). The capture is the source of the
    // recording, so it wins; `recording.m4a` alone means the crash came after the
    // export finished. Neither: nothing can be recovered.
    enum Source: Equatable, Sendable {
        case capture
        case recording
        case none
    }

    static func source(captureSeconds: Double?, recordingSeconds: Double?) -> Source {
        if let seconds = captureSeconds, seconds.isFinite, seconds > 0 { return .capture }
        if let seconds = recordingSeconds, seconds.isFinite, seconds > 0 { return .recording }
        return .none
    }

    // A capture that ended with an error but kept what it had written.
    static func incompleteName(_ baseName: String) -> String {
        "\(baseName) (incomplete)"
    }

    // A recording found in staging at launch: at least its last seconds are lost.
    static func recoveredName(info: Info?, fallbackDate: Date) -> String {
        let base = info?.baseName ?? "Recording \(nameFormatter.string(from: fallbackDate))"
        return "\(base) (recovered, incomplete)"
    }

    private static let nameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    // A video-audio export left by a build before LTR-81 in the app's temporary
    // directory: exactly "<UUID>.m4a".
    static func isStaleExport(name: String) -> Bool {
        guard name.hasSuffix(".m4a") else { return false }
        return UUID(uuidString: String(name.dropLast(4))) != nil
    }
}

// Keeps the Mac from idle-sleeping while recording or transcribing (LTR-81).
// One assertion per holder; holding twice keeps one, releasing twice is harmless.
// App-audio capture also keeps the display awake: ScreenCaptureKit stops capturing
// when an idle display sleep leads to the screen locking (LTR-78 runtime finding).
nonisolated final class KeepAwake {
    private let reason: String
    private let options: ProcessInfo.ActivityOptions
    private var activity: NSObjectProtocol?

    init(reason: String, keepsDisplayAwake: Bool = false) {
        self.reason = reason
        options = Self.options(keepsDisplayAwake: keepsDisplayAwake)
    }

    static func options(keepsDisplayAwake: Bool) -> ProcessInfo.ActivityOptions {
        keepsDisplayAwake
            ? [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled]
            : [.userInitiated, .idleSystemSleepDisabled]
    }

    var isHeld: Bool { activity != nil }

    func hold() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: options, reason: reason)
    }

    func release() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }

    deinit { release() }
}

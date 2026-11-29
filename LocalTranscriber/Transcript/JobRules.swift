import Foundation

// What a job is doing, reduced to what the job rules need (LTR-81).
nonisolated enum JobStatus: Sendable, Equatable {
    case waiting
    case running
    case complete
    case failed
    case cancelled

    // Only the job that is running can be cancelled; a waiting one is dismissed.
    var canCancel: Bool { self == .running }
    // A failed or cancelled job restarts from its source. A complete job is never
    // retried, so a retry cannot produce a second transcript.
    var canRetry: Bool { self == .failed || self == .cancelled }
    // A running job is never dismissed; it is cancelled first.
    var canDismiss: Bool { self != .running }
    // Nothing more happens to it unless the user acts.
    var isSettled: Bool { self == .complete || self == .failed || self == .cancelled }
}

// How a run ended. Cancellation wins over everything: a transcript that arrives
// after Cancel is discarded, and an error caused by the cancellation is not a failure.
nonisolated enum RunEnd: Sendable, Equatable {
    case completed
    case cancelled
    case failed

    static func of(taskCancelled: Bool, threw: Bool) -> RunEnd {
        if taskCancelled { return .cancelled }
        return threw ? .failed : .completed
    }
}

// The step a failure belongs to, named in the job's error (LTR-81 AC #7).
nonisolated enum JobStage: String, Sendable, Equatable {
    case acquire
    case prepare
    case transcribe
    case save

    var failureTitle: String {
        switch self {
        case .acquire: "Couldn’t get the media"
        case .prepare: "Couldn’t prepare the audio"
        case .transcribe: "Couldn’t transcribe"
        case .save: "Couldn’t save"
        }
    }
}

// The engine's progress steps (shown in the Processing row).
enum TranscriptionPhase: Sendable {
    case preparingVideo
    case preparingLanguage
    // Whisper: loading the model; the first load compiles it for this Mac.
    case preparingModel
    case transcribing

    var label: String {
        switch self {
        case .preparingVideo: "Preparing audio…"
        case .preparingLanguage: "Preparing language…"
        case .preparingModel: "Preparing Whisper model…"
        case .transcribing: "Transcribing…"
        }
    }

    // The stage a failure in this phase belongs to; before the first phase
    // (checks, model files, locale) it is preparation.
    static func failureStage(_ phase: TranscriptionPhase?) -> JobStage {
        phase == .transcribing ? .transcribe : .prepare
    }
}

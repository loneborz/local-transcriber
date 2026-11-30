import Foundation

// The composer's live waveform while recording (LTR-98): one loudness value per
// source per UI tick, from the samples the capture already receives. No FFT, no extra tap.
nonisolated enum LiveLevel {
    // Settings › General: "Show Live Waveform While Recording", on by default.
    static let preferenceKey = "showsLiveWaveform"

    // Quieter than this reads as silence; 0 dBFS is the top of the scale.
    static let floorDecibels: Float = -50

    // RMS of linear samples (-1...1) mapped onto a dB scale, 0...1.
    static func normalized(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        return min(max(1 - decibels / floorDecibels, 0), 1)
    }

    static func rms(sumOfSquares: Float, count: Int) -> Float {
        count > 0 ? (sumOfSquares / Float(count)).squareRoot() : 0
    }

    // How far the wave may swing at position t (0 = left edge, 1 = right edge): 0 at
    // both edges, rising smoothly to 1 over the outer 14 %, so each wave settles on the baseline.
    static func taper(_ t: Double) -> Double {
        let x = min(max(min(t, 1 - t) / 0.14, 0), 1)
        return x * x * (3 - 2 * x)
    }

    // The history (oldest first) read at position t with cosine interpolation, so the
    // envelope flows between samples instead of stepping, then tapered at the edges.
    static func envelope(_ values: [Float], at t: Double) -> Double {
        guard let last = values.indices.last, last > 0 else { return 0 }
        let position = min(max(t, 0), 1) * Double(last)
        let index = min(Int(position), last - 1)
        let mix = (1 - cos((position - Double(index)) * .pi)) / 2
        let value = Double(values[index]) * (1 - mix) + Double(values[index + 1]) * mix
        return value * taper(t)
    }
}

// The loudest level per source since the UI last read it. Sources never mix: app
// audio leaves the microphone at zero and the other way round.
nonisolated struct SourceLevels: Equatable, Sendable {
    var microphone: Float = 0
    var app: Float = 0

    mutating func record(_ level: Float, fromMicrophone: Bool) {
        if fromMicrophone {
            microphone = max(microphone, level)
        } else {
            app = max(app, level)
        }
    }

    // Returns the levels and starts again from silence.
    mutating func take() -> SourceLevels {
        defer { self = SourceLevels() }
        return self
    }
}

// The last `capacity` levels, oldest first. Fixed size: nothing grows while recording.
nonisolated struct LevelHistory: Equatable {
    private var storage: [Float]
    private var head = 0 // the oldest value's index

    init(capacity: Int) {
        storage = Array(repeating: 0, count: max(capacity, 1))
    }

    var capacity: Int { storage.count }

    mutating func push(_ level: Float) {
        storage[head] = min(max(level.isFinite ? level : 0, 0), 1)
        head = (head + 1) % storage.count
    }

    var values: [Float] { Array(storage[head...] + storage[..<head]) }
}

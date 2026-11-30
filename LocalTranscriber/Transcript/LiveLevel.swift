import Foundation

// The composer's live waveform while recording (LTR-98): one loudness value per
// UI tick, from the samples the capture already receives. No FFT, no extra tap.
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

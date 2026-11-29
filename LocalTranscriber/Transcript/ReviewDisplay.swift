import Foundation

nonisolated enum ReviewDisplay {
    static let textSizeKey = "reviewTextSize"
    static let timestampsKey = "reviewShowsLineTimestamps"
    static let defaultTextSize = ReviewTextSize.medium
    static let showsTimestampsByDefault = true

    // The widest of these timestamps with every digit as 0 (LTR-92). Drawn hidden in
    // monospaced digits, it sizes the timestamp column to this transcript: "0:00"
    // for short ones, "0:00:00" from an hour. "0:00" when there is no timestamp.
    static func gutterTemplate(for timestamps: [String?]) -> String {
        let widest = timestamps.compactMap { $0 }.max { $0.count < $1.count } ?? "0:00"
        return String(widest.map { $0.isNumber ? "0" : $0 })
    }
}

nonisolated enum ReviewTextSize: String, CaseIterable {
    case small, medium, large

    var title: String { rawValue.capitalized }

    var pointSize: Int {
        switch self {
        case .small: 12
        case .medium: 14
        case .large: 17
        }
    }
}

// A timed line can be labelled even when there is no valid playback target.
nonisolated struct ReviewLineTimestamp: Equatable {
    let text: String?
    let seekLabel: String?

    init(_ line: ReviewLine, playableDuration: Double?) {
        text = line.start.map(TimestampFormat.string)
        if let text, let playableDuration, LineTimeline.seekTarget(for: line, audioDuration: playableDuration) != nil {
            seekLabel = "Play from \(text)"
        } else {
            seekLabel = nil
        }
    }
}

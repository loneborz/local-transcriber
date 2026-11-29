import Foundation

nonisolated enum ReviewDisplay {
    static let textSizeKey = "reviewTextSize"
    static let timestampsKey = "reviewShowsLineTimestamps"
    static let defaultTextSize = ReviewTextSize.medium
    static let showsTimestampsByDefault = true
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

import Foundation

// Search within the transcript that is open in Review (LTR-79, doc-3 Addendum 10).
// Pure and stateless: it reads the texts the view shows and keeps nothing.
nonisolated enum TranscriptSearch {
    struct Match: Equatable, Sendable {
        // Index of the row (review line or Markdown block) in display order.
        var row: Int
        var range: Range<String.Index>
    }

    // Every case-insensitive occurrence of `query` in `rows`, in reading order.
    // Occurrences do not overlap. A query that is empty or only whitespace matches nothing.
    static func matches(of query: String, in rows: [String]) -> [Match] {
        guard !query.allSatisfy(\.isWhitespace) else { return [] }
        var found: [Match] = []
        for (row, text) in rows.enumerated() {
            var from = text.startIndex
            while from < text.endIndex,
                  let range = text.range(of: query, options: .caseInsensitive, range: from..<text.endIndex) {
                found.append(Match(row: row, range: range))
                from = range.upperBound
            }
        }
        return found
    }

    // The match after (`forward`) or before `current`, wrapping around at either
    // end, as Find does on macOS. With no current match, next is the first and
    // previous the last. Nil when there are no matches.
    static func step(from current: Int?, forward: Bool, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return forward ? 0 : count - 1 }
        return (current + (forward ? 1 : count - 1)) % count
    }

    // What the field says about the matches, also announced to VoiceOver.
    static func status(count: Int, current: Int?) -> String {
        if count == 0 { return "No matches" }
        if let current { return "\(current + 1) of \(count)" }
        return count == 1 ? "1 match" : "\(count) matches"
    }
}

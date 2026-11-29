import Foundation
@testable import TranscriptCore

// Legacy YouTube source packages (v0.6-v0.9, doc-3 Addendum 14): the app no longer
// writes them but still lists, opens, plays and copies them. Their Markdown exactly
// as the v0.9 renderer wrote it, for the reader tests; MarkdownRegressionTests
// holds it byte for byte to the package goldens.
struct LegacyVideo {
    var url: URL
    var title: String
    var channel: String?
    var uploadDate: String?
}

enum LegacyPackage {
    static func markdown(_ transcript: Transcript, video: LegacyVideo) -> String {
        let file = transcript.sourceURL
        let fileHeader = "# \(file.deletingPathExtension().lastPathComponent)\n\n**Source:** `\(file.lastPathComponent)`"
        let rendered = TranscriptMarkdownRenderer.render(transcript)
        precondition(rendered.hasPrefix(fileHeader))
        var lines = ["**Source:** \(video.url.absoluteString)"]
        if let channel = video.channel { lines.append("**Channel:** \(channel)") }
        if let published = video.uploadDate { lines.append("**Published:** \(published)") }
        let title = video.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "# \(title)\n\n" + lines.joined(separator: "  \n") + rendered.dropFirst(fileHeader.count)
    }
}

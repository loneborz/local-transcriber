import XCTest
@testable import TranscriptCore

// The goldens in Fixtures/golden were produced by the renderer at HEAD 094d0dd
// (before the timing sidecar work) from Fixtures/render-fixtures.json. The two
// package goldens are legacy YouTube source packages (no longer written, still
// read, doc-3 Addendum 14); they pin the reader tests' fixture Markdown.
final class MarkdownRegressionTests: XCTestCase {
    private struct Case: Decodable {
        struct Segment: Decodable { let start, end: Double; let text: String }
        struct Source: Decodable {
            let url, title: String
            let channel, uploadDate: String?
        }
        let name, sourcePath, locale, transcriber: String
        let duration: Double?
        let source: Source?
        let segments: [Segment]

        var transcript: Transcript {
            Transcript(
                sourceURL: URL(fileURLWithPath: sourcePath),
                localeIdentifier: locale,
                transcriber: TranscriptTranscriber(rawValue: transcriber)!,
                duration: duration,
                segments: segments.map { TranscriptSegment(startTime: $0.start, endTime: $0.end, text: $0.text) }
            )
        }

        func markdown(_ transcript: Transcript) -> String {
            guard let source else { return TranscriptMarkdownRenderer.render(transcript) }
            return LegacyPackage.markdown(transcript, video: LegacyVideo(
                url: URL(string: source.url)!, title: source.title, channel: source.channel, uploadDate: source.uploadDate))
        }
    }

    private func fixtures() throws -> [Case] {
        let url = Bundle.module.url(forResource: "Fixtures/render-fixtures", withExtension: "json")!
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    func testRenderedMarkdownIsByteIdenticalToTheHEADGoldens() throws {
        let cases = try fixtures()
        XCTAssertEqual(cases.count, 8)
        for fixture in cases {
            let golden = try Data(contentsOf: Bundle.module.url(
                forResource: "Fixtures/golden/\(fixture.name)", withExtension: "md")!)
            let rendered = Data(fixture.markdown(fixture.transcript).utf8)
            XCTAssertEqual(rendered, golden, "\(fixture.name) differs from the HEAD 094d0dd golden")
        }
    }

    // doc-3 Addendum 15: the app is renamed LocalScript. The goldens were
    // written under the Local Transcriber name and must stay recognized; the
    // format names no app, so new output is the same format and needs no
    // second header variant.
    func testTranscriptsFromBeforeTheRenameStayRecognizedAndTheFormatNamesNoApp() throws {
        for fixture in try fixtures() {
            let golden = try String(contentsOf: Bundle.module.url(
                forResource: "Fixtures/golden/\(fixture.name)", withExtension: "md")!, encoding: .utf8)
            XCTAssertNotNil(TranscriptMarkdown.parse(golden), fixture.name)
            let rendered = fixture.markdown(fixture.transcript)
            for name in ["Local Transcriber", "LocalTranscriber", "LocalScript"] {
                XCTAssertFalse(rendered.contains(name), "\(fixture.name) names \(name)")
            }
        }
    }

    func testRecognitionDataNeverChangesTheMarkdown() throws {
        for fixture in try fixtures() {
            var transcript = fixture.transcript
            let before = fixture.markdown(transcript)
            transcript.recognition = TimedRecognition(results: [
                RecognitionResult(start: 0, end: 1, units: [
                    RecognitionUnit(text: "Other", kind: .word, start: 0, end: 1),
                    RecognitionUnit(text: "text", kind: .word, start: .nan, end: nil),
                ])
            ])
            XCTAssertEqual(fixture.markdown(transcript), before, fixture.name)
        }
    }
}

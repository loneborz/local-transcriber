import AppKit
import SwiftUI

// A saved transcript, read-only, in the detail pane. The Markdown file is the
// authority for the text; timestamps appear only when its timing sidecar is
// valid for these exact bytes (see TranscriptReview). Nothing here writes.
struct TranscriptReviewView: View {
    let item: LibraryTranscript
    // The window's one player; it shows state for this transcript only while it
    // is the one that was prepared (`player.itemID == item.id`).
    let player: AudioReviewPlayer

    private enum Phase {
        case loading
        case loaded(TranscriptReview)
        case failed(String)
    }

    @State private var phase = Phase.loading
    // Confirmation lives in this view only; every click restarts the reset task.
    @State private var copied = false
    @State private var copyClicks = 0
    @State private var copyFailed = false
    // Follow-along: on while playback should keep the active line in view; the
    // user scrolling away turns it off, Jump to Playing (or a new play) turns it on.
    @State private var following = true
    @State private var activeLineVisible = true
    @State private var visibleLines = VisibleLines()
    @State private var scrubbing = false
    @State private var scrubTime = 0.0
    // In-transcript search (LTR-79): held in memory only, never written anywhere.
    @State private var query = ""
    @State private var matches: [TranscriptSearch.Match] = []
    @State private var matchRanges: [Int: [Range<String.Index>]] = [:]
    @State private var currentMatch: Int?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedWithBookmarks = false
    @AppStorage(ReviewDisplay.textSizeKey) private var textSize = ReviewDisplay.defaultTextSize
    @AppStorage(ReviewDisplay.timestampsKey) private var showsLineTimestamps = ReviewDisplay.showsTimestampsByDefault

    private var transcriptFont: Font { .system(size: CGFloat(textSize.pointSize)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if copyFailed {
                Text("Could not copy the transcript to the clipboard.")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 4)
            }

            audioStatus

            if let notice {
                Label {
                    Text(notice)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }

            transcript
        }
        .frame(maxWidth: 720, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        // Reloads when another transcript is chosen or the file changed on disk, not
        // when only its library state (pinned, archived) changed: that must not stop playback.
        .task(id: ReloadKey(url: item.markdownURL, savedAt: item.savedAt)) { await load() }
        .onChange(of: query) { updateMatches() }
    }

    private var loaded: TranscriptReview? {
        if case .loaded(let review) = phase { review } else { nil }
    }

    private var notice: String? { loaded?.state.notice }

    // MARK: header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(metadata)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                copy()
            } label: {
                // The hidden "Copied" reserves its width so the button does not shift.
                ZStack {
                    Text("Copied").hidden()
                    Text(copied ? "Copied" : "Copy")
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help("Copy the transcript as Markdown (⇧⌘C)")
            .accessibilityLabel("Copy transcript as Markdown")
            .accessibilityValue(copied ? "Copied" : "")
            .task(id: copyClicks) {
                guard copied else { return }
                try? await Task.sleep(for: .milliseconds(1500))
                if !Task.isCancelled { copied = false }
            }

            // Only for a recording with bookmarks (LTR-36): the standard Copy text plus a
            // timestamp appendix. Standard Copy above is unchanged.
            if !(loaded?.bookmarks.bookmarks.isEmpty ?? true) {
                Button {
                    copyWithBookmarks()
                } label: {
                    ZStack {
                        Text("Copied").hidden()
                        Text(copiedWithBookmarks ? "Copied" : "Copy with Bookmarks")
                    }
                }
                .help("Copy the transcript as Markdown followed by its bookmarks")
                .accessibilityLabel("Copy transcript with bookmarks")
                .accessibilityValue(copiedWithBookmarks ? "Copied" : "")
                .task(id: copiedWithBookmarks) {
                    guard copiedWithBookmarks else { return }
                    try? await Task.sleep(for: .milliseconds(1500))
                    if !Task.isCancelled { copiedWithBookmarks = false }
                }
            }

            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.markdownURL])
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("Show the Markdown file in Finder (⇧⌘R)")
            .accessibilityLabel("Reveal transcript in Finder")
        }
        .padding(.horizontal, 4)
    }

    // "Created <date>" when the entry records one; otherwise "Saved <date>" with the
    // file's save date. Then length, language and transcriber, from the header.
    private var metadata: String {
        let header = loaded?.header ?? item.header
        var parts = [item.createdAt.map { "Created \($0.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "Saved \(item.savedAt.formatted(date: .abbreviated, time: .shortened))"]
        if let duration = header.duration { parts.append(TimestampFormat.string(duration)) }
        if let language = header.language {
            parts.append(Locale.current.localizedString(forIdentifier: language) ?? language)
        }
        if let transcriber = header.transcriber { parts.append(transcriber) }
        return parts.joined(separator: " · ")
    }

    // MARK: body

    @ViewBuilder
    private var transcript: some View {
        switch phase {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
        case .loaded(let review):
            ScrollViewReader { proxy in
                VStack(spacing: 10) {
                    searchBar(proxy: proxy)

                    let placed = placedBookmarks(in: review)
                    let unanchored = placed.filter { $0.line == nil }
                    if !unanchored.isEmpty {
                        BookmarkStrip(title: "Bookmarks", placed: unanchored, canPlay: canSeek) { seek(to: $0, proxy: proxy) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if review.bookmarks == .unreadable {
                        Text("This recording’s bookmarks can’t be read.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            switch review.body {
                            case .timed(let lines):
                                let anchored = Dictionary(grouping: placed.filter { $0.line != nil }) { $0.line! }
                                let gutter = ReviewDisplay.gutterTemplate(for: lines.map { $0.start.map(TimestampFormat.string) })
                                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                    // Bookmarks above their line, outside the row's tap area and
                                    // independent of the timestamp gutter (LTR-53).
                                    if let marks = anchored[index] {
                                        // Starts where the line's text starts (LTR-92).
                                        HStack(spacing: TimedLineRow.spacing) {
                                            if showsLineTimestamps { TimedLineRow.gutter(gutter) }
                                            BookmarkStrip(title: nil, placed: marks, canPlay: canSeek) { seek(to: $0, proxy: proxy) }
                                        }
                                        .padding(.leading, TimedLineRow.leadingInset)
                                    }
                                    TimedLineRow(
                                        text: highlighted(line.text, row: index) ?? AttributedString(line.text),
                                        font: transcriptFont,
                                        timestamp: ReviewLineTimestamp(line, playableDuration: canSeek ? player.duration : nil),
                                        showsTimestamp: showsLineTimestamps,
                                        gutter: gutter,
                                        isActive: ownsPlayer && player.activeLine == index,
                                        onSeek: { seek(to: line, proxy: proxy) }
                                    )
                                    .id(index)
                                    .onScrollVisibilityChange(threshold: 0.5) { visible in
                                        noteVisibility(of: index, visible)
                                    }
                                }
                            case .markdown(let blocks):
                                if blocks.isEmpty {
                                    emptyTranscript
                                }
                                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                                    MarkdownBlockRow(
                                        block: block, text: highlighted(block.text, row: index), font: transcriptFont
                                    )
                                    .id(index)
                                }
                            }
                        }
                        .padding(12)
                    }
                    // A phase of .interacting or .decelerating is the user's own scrolling;
                    // scrollTo from here reports .animating (or nothing), so it never
                    // turns follow-along off by mistake.
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting || phase == .decelerating { following = false }
                    }
                    .onChange(of: player.activeLine) { _, line in
                        visibilityChanged()
                        if following, player.isPlaying, let line { scroll(to: line, proxy: proxy) }
                    }
                    .onChange(of: player.isPlaying) { _, playing in
                        if playing { following = true }
                    }
                    .background(Theme.raised)
                    .surface()
                    .overlay(alignment: .bottom) {
                        if showsJump {
                            Button {
                                following = true
                                if let line = player.activeLine { scroll(to: line, proxy: proxy) }
                            } label: {
                                Label("Jump to Playing", systemImage: "arrow.down.to.line")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 10)
                            .help("Scroll to the line being played and follow it again")
                        }
                    }
                }
            }
        }
    }

    // MARK: search

    // A field above the transcript, the match count, and previous and next.
    // Typing only highlights and counts, so playback and follow-along carry on;
    // Return or ⌘G moves to the next match, ⇧⌘G to the previous one (both wrap),
    // ⌘F puts the cursor in the field and Escape clears it.
    private func searchBar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                // Also the ⌘F target; hidden from VoiceOver, which reaches the field itself.
                Button {
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut("f")
                .help("Search this transcript (⌘F)")
                .accessibilityHidden(true)

                TextField("Search transcript", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { selectMatch(forward: true, proxy: proxy) }
                    .onExitCommand { query = "" }
                    .accessibilityLabel("Search transcript")

                if !isBlank(query) {
                    Text(TranscriptSearch.status(count: matches.count, current: currentMatch))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("Matches")
                        .accessibilityValue(TranscriptSearch.status(count: matches.count, current: currentMatch))
                }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear the search (Escape)")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.raised)
            .surface()

            Button {
                selectMatch(forward: false, proxy: proxy)
            } label: {
                Image(systemName: "chevron.up").frame(width: 14, height: 14)
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(matches.isEmpty)
            .help("Previous match (⇧⌘G)")
            .accessibilityLabel("Previous match")

            Button {
                selectMatch(forward: true, proxy: proxy)
            } label: {
                Image(systemName: "chevron.down").frame(width: 14, height: 14)
            }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(matches.isEmpty)
            .help("Next match (⌘G)")
            .accessibilityLabel("Next match")

            Menu("View Options") {
                Picker("Text Size", selection: $textSize) {
                    ForEach(ReviewTextSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                Toggle("Show Line Timestamps", isOn: $showsLineTimestamps)
            }
            .fixedSize()
        }
    }

    private func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    // The texts the rows show, in the order they are shown.
    private func rowTexts(_ review: TranscriptReview) -> [String] {
        switch review.body {
        case .timed(let lines): lines.map(\.text)
        case .markdown(let blocks): blocks.map(\.text)
        }
    }

    private func updateMatches() {
        matches = loaded.map { TranscriptSearch.matches(of: query, in: rowTexts($0)) } ?? []
        matchRanges = Dictionary(grouping: matches, by: \.row).mapValues { $0.map(\.range) }
        currentMatch = nil
        if !isBlank(query) { announce() }
    }

    // Selecting a result: scroll to its row and, when the audio is ready and the line
    // has a time, move the playhead to the line's start. Playing or paused stays as it
    // was; when the playhead moved, follow-along keeps the match's line in view.
    private func selectMatch(forward: Bool, proxy: ScrollViewProxy) {
        guard let next = TranscriptSearch.step(from: currentMatch, forward: forward, count: matches.count) else { return }
        currentMatch = next
        let row = matches[next].row
        if case .timed(let lines)? = loaded?.body, canSeek, lines.indices.contains(row),
           let target = LineTimeline.seekTarget(for: lines[row], audioDuration: player.duration) {
            player.seek(to: target)
            following = true
        } else {
            // Following would pull the view back to the playing line.
            following = false
        }
        scroll(to: row, proxy: proxy)
        announce()
    }

    private func announce() {
        AccessibilityNotification.Announcement(TranscriptSearch.status(count: matches.count, current: currentMatch)).post()
    }

    // The row's text with every match tinted and the current one marked strongest.
    private func highlighted(_ text: String, row: Int) -> AttributedString? {
        guard let ranges = matchRanges[row] else { return nil }
        let current = currentMatch.flatMap { matches.indices.contains($0) && matches[$0].row == row ? matches[$0].range : nil }
        let find = Color(nsColor: .findHighlightColor)
        var attributed = AttributedString(text)
        for range in ranges {
            guard let span = Range<AttributedString.Index>(range, in: attributed) else { continue }
            if range == current {
                attributed[span].backgroundColor = find
                attributed[span].foregroundColor = .black
            } else {
                attributed[span].backgroundColor = find.opacity(0.35)
            }
        }
        return attributed
    }

    // MARK: audio

    private var ownsPlayer: Bool { player.itemID == item.id }
    private var canSeek: Bool { ownsPlayer && player.isReady }

    // Visible only when the user has left the playing line behind.
    private var showsJump: Bool {
        ownsPlayer && player.isReady && !following && player.activeLine != nil && !activeLineVisible
    }

    @ViewBuilder
    private var audioStatus: some View {
        if loaded != nil, ownsPlayer {
            switch player.phase {
            case .none:
                EmptyView()
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading audio…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            case .unavailable(let availability):
                if let statement = availability.statement {
                    Label {
                        Text(statement).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "speaker.slash").accessibilityHidden(true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                }
            case .ready:
                playerBar
            }
            if let error = player.playbackError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var playerBar: some View {
        HStack(spacing: 10) {
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : (player.hasFinished ? "arrow.counterclockwise" : "play.fill"))
                    .frame(width: 16, height: 16)
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .help(player.isPlaying ? "Pause (⌥⌘P)" : "Play (⌥⌘P)")
            .accessibilityLabel(player.isPlaying ? "Pause" : (player.hasFinished ? "Play from start" : "Play"))

            Text(TimestampFormat.string(scrubbing ? scrubTime : player.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)

            Slider(
                // While the mouse drags, only the thumb moves and the seek happens on release.
                // Any other change (VoiceOver, keyboard arrows) is a finished gesture: seek now.
                value: Binding(
                    get: { scrubbing ? scrubTime : player.currentTime },
                    set: { value in
                        if scrubbing { scrubTime = value } else { player.seek(to: value) }
                    }),
                in: 0...max(player.duration, 0.1)
            ) { editing in
                if editing { scrubTime = player.currentTime }
                scrubbing = editing
                if !editing { player.seek(to: scrubTime) }
            }
            .controlSize(.small)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(TimestampFormat.string(scrubbing ? scrubTime : player.currentTime)) of \(TimestampFormat.string(player.duration))")

            Text(TimestampFormat.string(player.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.raised)
        .surface()
    }

    // Where each bookmark is shown (doc-3 Addendum 12 B.2). Playability needs this
    // view's audio to be ready; the time itself is never changed.
    private func placedBookmarks(in review: TranscriptReview) -> [BookmarkPlacement.Placed] {
        let marks = review.bookmarks.bookmarks
        guard !marks.isEmpty else { return [] }
        var lines: [ReviewLine] = []
        if case .timed(let timed) = review.body { lines = timed }
        return BookmarkPlacement.place(marks, lines: lines, audioDuration: canSeek ? player.duration : nil)
    }

    // A click on a bookmark: seek to its exact recorded instant and play, and follow
    // again, as for a line (LTR-36). The search query and match are left alone.
    private func seek(to placed: BookmarkPlacement.Placed, proxy: ScrollViewProxy) {
        guard canSeek, placed.isPlayable else { return }
        player.seek(to: placed.bookmark.seconds)
        player.play()
        following = true
        if let active = player.activeLine { scroll(to: active, proxy: proxy) }
    }

    // A click on a timestamp: seek there and play, and follow again.
    private func seek(to line: ReviewLine, proxy: ScrollViewProxy) {
        guard player.play(from: line) else { return }
        following = true
        if let active = player.activeLine { scroll(to: active, proxy: proxy) }
    }

    private func scroll(to line: Int, proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(line, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(line, anchor: .center) }
        }
    }

    // Which rows are on screen, kept outside observation so scrolling does not
    // re-render the list; only the "active line visible" flag is published.
    private func noteVisibility(of index: Int, _ visible: Bool) {
        if visible { visibleLines.rows.insert(index) } else { visibleLines.rows.remove(index) }
        visibilityChanged()
    }

    private func visibilityChanged() {
        let visible = player.activeLine.map { visibleLines.rows.contains($0) } ?? true
        if visible != activeLineVisible { activeLineVisible = visible }
    }

    private var emptyTranscript: some View {
        Text("No speech was recognized in this recording.")
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
    }

    // MARK: actions

    // Reads the file again so the clipboard gets what is on disk now, byte for
    // byte as text without a leading YAML block (LTR-37); nothing is regenerated
    // from the parsed transcript.
    private func copy() {
        copyClicks += 1
        guard let data = try? Data(contentsOf: item.markdownURL),
              let text = String(data: data, encoding: .utf8) else {
            copied = false
            copyFailed = true
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(TranscriptMarkdown.withoutFrontmatter(text), forType: .string)
        copyFailed = !copied
    }

    // Standard Copy's text with the bookmarks appended (BookmarkExport); the file on
    // disk is read as for Copy and never changed.
    private func copyWithBookmarks() {
        guard let review = loaded,
              let data = try? Data(contentsOf: item.markdownURL),
              let text = String(data: data, encoding: .utf8) else {
            copiedWithBookmarks = false
            copyFailed = true
            return
        }
        let output = BookmarkExport.copyText(
            markdown: text, bookmarks: review.bookmarks.bookmarks, audioDuration: canSeek ? player.duration : nil)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copiedWithBookmarks = pasteboard.setString(output, forType: .string)
        copyFailed = !copiedWithBookmarks
    }

    private func load() async {
        phase = .loading
        updateMatches()
        copied = false
        copyFailed = false
        let item = item
        // File reads and the sidecar decode stay off the main thread.
        let result = await Task.detached(priority: .userInitiated) {
            Result { try TranscriptReview.load(item) }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let review):
            phase = .loaded(review)
            // A query typed earlier stays and is matched against this transcript.
            updateMatches()
            following = true
            visibleLines.rows.removeAll()
            // Only valid, matching timing makes lines seekable; otherwise audio (if any)
            // plays but no line is a seek target.
            var lines: [ReviewLine] = []
            if case .timed(let timed) = review.body { lines = timed }
            await player.prepare(for: item, transcriptDuration: review.header.duration, lines: lines)
        case .failure(let error):
            phase = .failed("This transcript can’t be opened: \(error.localizedDescription)")
        }
    }
}

// Numbered bookmark buttons (LTR-36): above their line, or as the compact list of
// unanchored ones. A mark outside the playable audio stays listed, disabled.
private struct BookmarkStrip: View {
    let title: String?
    let placed: [BookmarkPlacement.Placed]
    let canPlay: Bool
    let onSelect: (BookmarkPlacement.Placed) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let title {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(placed, id: \.bookmark.number) { mark in
                Button {
                    onSelect(mark)
                } label: {
                    Label("\(mark.bookmark.number) · \(TimestampFormat.string(mark.bookmark.seconds))", systemImage: "bookmark.fill")
                        .font(.caption.monospacedDigit())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!(canPlay && mark.isPlayable))
                .help(help(for: mark))
                .accessibilityLabel(mark.bookmark.label)
                .accessibilityHint(help(for: mark))
            }
        }
        .padding(.vertical, 2)
    }

    private func help(for mark: BookmarkPlacement.Placed) -> String {
        if !canPlay { return "Play from this bookmark when the audio is available" }
        return mark.isPlayable ? "Play from this bookmark" : "This bookmark is past the end of the saved audio"
    }
}

// A sidecar-derived line: its start time (a button when the audio can be played
// from there), then the text. The active line is marked with the system accent.
private struct TimedLineRow: View {
    let text: AttributedString
    let font: Font
    let timestamp: ReviewLineTimestamp
    let showsTimestamp: Bool
    // ReviewDisplay.gutterTemplate of the transcript: sizes the timestamp column.
    let gutter: String
    let isActive: Bool
    let onSeek: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    // Clear of the active line's leading bar; also where text starts without timestamps.
    static let leadingInset: CGFloat = 10
    static let spacing: CGFloat = 12
    static let timestampFont = Font.caption.monospacedDigit()

    // The column's width: the widest timestamp, drawn but never shown or read.
    static func gutter(_ template: String) -> some View {
        Text(template).font(timestampFont).hidden().accessibilityHidden(true)
    }

    private var canSeek: Bool { timestamp.seekLabel != nil }
    private var increasedContrast: Bool { contrast == .increased }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            if showsTimestamp {
                // Right-aligned in a column as wide as the transcript's widest time (LTR-92).
                ZStack(alignment: .trailing) {
                    Self.gutter(gutter)
                    if let time = timestamp.text, let label = timestamp.seekLabel {
                        playButton(label) { Text(time) }
                            .foregroundStyle(timestampStyle)
                    } else {
                        Text(timestamp.text ?? "")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(timestamp.text == nil)
                    }
                }
                .font(Self.timestampFont)
            }
            Text(text)
                .font(font)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !showsTimestamp, let label = timestamp.seekLabel {
                playButton(label) {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .frame(width: 18)
                }
                .foregroundStyle(.primary)
            }
        }
        .padding(.vertical, 4)
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 4)
        // A click anywhere on a seekable line plays from it. Dragging to select
        // text is not a tap, so selection is left alone; the extra clicks of a
        // double or triple click (word or line selection) do not seek again.
        // Simultaneous because selectable text swallows a plain onTapGesture.
        .contentShape(Rectangle())
        // The whole line seeks, so hovering it is what brightens its timestamp.
        .onHover { hovering = canSeek && $0 }
        .simultaneousGesture(TapGesture().onEnded {
            if canSeek, (NSApp.currentEvent?.clickCount ?? 1) <= 1 { onSeek() }
        })
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(increasedContrast ? 0.32 : 0.24))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: increasedContrast ? 5 : 4)
                            .padding(.vertical, 3)
                    }
            }
        }
        .accessibilityElement(children: canSeek ? .contain : .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityValue(isActive ? "Current playback line" : "")
    }

    // Quiet at rest, no underline (doc-2, LTR-92): secondary ink, the primary ink
    // while the line is hovered, and the accent of the active-line bar while it plays.
    private var timestampStyle: AnyShapeStyle {
        if isActive { AnyShapeStyle(Color.accentColor) }
        else if hovering { AnyShapeStyle(.primary) }
        else { AnyShapeStyle(.secondary) }
    }

    private func playButton<Label: View>(_ label: String, @ViewBuilder content: () -> Label) -> some View {
        Button(action: onSeek, label: content)
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(label)
            .accessibilityLabel(label)
    }
}

// Rows on screen. A reference type held in @State: mutating it publishes nothing.
private final class VisibleLines {
    var rows = Set<Int>()
}

// The Markdown as saved. A minute heading is shown as a heading, never as a
// sentence time.
private struct MarkdownBlockRow: View {
    let block: TranscriptMarkdown.Block
    // The text with search highlights; nil when the block has no match.
    let text: AttributedString?
    let font: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let heading = block.heading {
                Text(heading)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            if !block.text.isEmpty {
                Text(text ?? AttributedString(block.text))
                    .font(font)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct ReloadKey: Equatable {
    var url: URL
    var savedAt: Date
}

import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers

extension FocusedValues {
    @Entry var pasteMedia: WindowAction?
    // Add Bookmark (⌘B) for this window's recording, present only while Mark is available (LTR-36).
    @Entry var addBookmark: WindowAction?
    @Entry var refreshTranscripts: WindowAction?
    @Entry var libraryCommands: LibraryCommands?
}

// A window's menu action. Every body pass publishes its focused values again, and a
// closure never equals the previous one: the menus would rebuild, the window would
// update and publish again, every frame, for as long as it is frontmost (LTR-68).
// So a value equals the last one from the same window, and the menu keeps calling
// the first action. That action reads the window's @State live, but any other view
// state (such as @AppStorage) as it was then: such state goes in `inputs`, so a
// change publishes a new action (LTR-70).
struct WindowAction: Equatable {
    let window: UUID
    var inputs: AnyHashable? = nil
    let perform: () -> Void

    func callAsFunction() { perform() }

    static func == (a: Self, b: Self) -> Bool { a.window == b.window && a.inputs == b.inputs }
}

// A question the library asks before it acts, or a failure it reports.
private enum LibraryPrompt {
    case rename(LibraryTranscript)
    case trash(LibraryTranscript)
    case renameFolder(LibraryFolder)
    case trashFolder(LibraryFolder, entries: Int)
    // The folder holds files the app did not create, so it is not trashed from here.
    case folderNeedsReview(LibraryFolder, names: [String])
    case failure(title: String, reason: String)
    // The job's transcript was not saved; dismissing it loses the transcript.
    case discardUnsaved(TranscriptionJob)
    // A waiting recording's folder goes to the Trash (LTR-91).
    case trashRecording(PendingInput)
}

struct ContentView: View {
    // Shared by all windows and Settings; owned by the app.
    let destination: OutputDestination
    // One queue for the whole app (see MyApp); every window shows and feeds it.
    let queue: BatchQueue
    @State private var recorder = Recorder()
    @State private var isTargeted = false
    @FocusState private var isImportZoneFocused: Bool
    @State private var notice: String?
    @State private var folderSheet: FolderSheetRequest?
    @State private var library = LibraryStore()
    @State private var selection: SidebarSelection? = .newTranscription
    // A folder row the user selected (LTR-93). Only the sidebar shows it: `selection`
    // keeps what the detail pane shows, so browsing folders never closes a transcript.
    @State private var selectedFolder: LibraryFolder.ID?
    // Bumped when the List deselects the selected row, so it draws the selection again.
    @State private var sidebarRefresh = 0
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    // The window's only audio player (see AudioReviewPlayer).
    @State private var player = AudioReviewPlayer()
    @State private var prompt: LibraryPrompt?
    @State private var promptText = ""
    // Tells this window's menu actions from another window's (see WindowAction).
    @State private var windowID = UUID()
    // Opens the transcript this window asked for once the request settles (LTR-72).
    @State private var autoOpen = ReviewAutoOpen()
    // Read only here: Settings > Models is the one place that changes it.
    @AppStorage(TranscriptionEngine.preferenceKey) private var engine = TranscriptionEngine.appleSpeech
    @AppStorage(LiveLevel.preferenceKey) private var showsLiveWaveform = true
    @Environment(\.openSettings) private var openSettings
    @Binding private var settingsPage: SettingsPage

    init(destination: OutputDestination, queue: BatchQueue, settingsPage: Binding<SettingsPage>) {
        self.destination = destination
        self.queue = queue
        _settingsPage = settingsPage
    }

    private let supportedExtensions = [
        "mp4",
        "mov",
        "m4a",
        "mp3",
        "wav"
    ]

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            WorkspaceSidebar(
                queue: queue,
                jobs: queue.jobs,
                processing: processingActions,
                isRecording: !recorder.isIdle,
                // Not beside the composer, which has the full controls (LTR-95).
                recordingBanner: recorder.isIdle || selectedTranscript == nil ? nil : AnyView(sidebarRecordingStatus),
                library: library,
                destination: destination.status,
                selection: sidebarSelection,
                onRefresh: { refreshLibrary() },
                onRequest: handle
            )
            .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            VStack(spacing: 0) {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                footer
            }
            .frame(minWidth: 640, minHeight: 368)
        }
        // The title bar says where the user is (see `contextTitle`).
        .navigationTitle(contextTitle)
        // The paper continues under the title bar.
        .containerBackground(Theme.paper, for: .window)
        .contentShape(Rectangle())
        // Closing the window while it records asks first (RecordingCloseGuard).
        .background(RecordingCloseGuard(recorder: recorder))
        .dropDestination(for: URL.self) { urls, _ in
            addInput(urls)
        } isTargeted: { targeted in
            isTargeted = targeted
        }
        .focusedSceneValue(\.pasteMedia, WindowAction(window: windowID, perform: pasteFromClipboard))
        .focusedSceneValue(\.addBookmark, bookmarkCommand)
        .focusedSceneValue(\.refreshTranscripts, WindowAction(window: windowID) { refreshLibrary() })
        .focusedSceneValue(\.libraryCommands, LibraryCommands(
            window: windowID, selected: selectedTranscript, canCreateFolder: destination.isReady, request: handle))
        .modifier(LibraryPromptModifier(prompt: $prompt, text: $promptText, commit: commit))
        // New Folder and Edit Icon… (LTR-94): name, icon and tint in one sheet.
        .sheet(item: $folderSheet) { request in
            FolderIconSheet(request: request, initial: { if case .edit(let folder) = request { library.icon(for: folder) } else { nil } }()) { name, icon in
                finishFolderSheet(request, name: name, icon: icon)
            }
        }
        // Another window changed files: look again.
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { note in
            if (note.object as? LibraryStore) !== library { refreshLibrary(recheckFolder: false) }
        }
        .onAppear {
            // Makes this window's work count in the app-wide guards (Settings, folder).
            destination.register(queue, recorder)
            recorder.refreshApps()
            library.refresh(folder: destination.readyFolder)
        }
        // Closing the window must not leave a recording running unseen.
        .onDisappear {
            recorder.cancel()
            player.stop()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            recorder.refreshApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            recorder.refreshApps()
        }
        // The library follows the output folder, a saved job, and the app coming
        // back to the front (files may have changed meanwhile).
        .onChange(of: destination.readyFolder) { _, folder in
            library.refresh(folder: folder)
        }
        .onChange(of: folderBlocked) { _, blocked in
            if !blocked && notice == Self.folderBlockedNotice { notice = nil }
        }
        // A saved job of this window's request, the queue settling and a rescan can each
        // be the last thing the automatic open waits for. A rescan also offers
        // recordings that were saved but never transcribed (after a quit, for example).
        .onChange(of: queue.lastSaved?.id) {
            if let job = queue.lastSaved, job.requester == windowID, let url = job.savedTranscriptURL {
                autoOpen.saved(url)
            }
            openFinishedTranscript()
        }
        .onChange(of: queue.isQuiet) { openFinishedTranscript() }
        .onChange(of: library.revision) {
            queue.offer(library.untranscribed)
            openFinishedTranscript()
        }
        // A transcript is new until it is opened: opening it (and only that) clears the badge.
        .onChange(of: selection) { _, new in
            markOpened(new)
            // The app opened something (an automatic open, a vanished item): it is highlighted.
            selectedFolder = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLibrary()
        }
        // A selection that no longer exists (job joined to its library entry, item
        // removed outside the app, folder changed) goes back to New Transcription.
        .onChange(of: library.items) { selectionStillExists() }
        // Audio belongs to the open transcript only: any other selection silences it.
        .onChange(of: selection) { _, new in
            if let id = new?.transcriptID, player.itemID == id || player.isCarrying(to: id) { return }
            player.stop()
        }
    }

    private func refreshLibrary(recheckFolder: Bool = true) {
        // Re-resolves the folder so one that went away shows its unavailable status.
        // Not while any window's queue or recording uses the shared folder.
        if recheckFolder && destination.canChangeFolder { destination.refresh() }
        library.refresh(folder: destination.readyFolder)
    }

    private var selectedTranscript: LibraryTranscript? {
        selection?.transcriptID.flatMap { id in library.items.first { $0.id == id } }
    }

    // MARK: library actions

    private func handle(_ request: LibraryRequest) {
        switch request {
        case .rename(let item):
            promptText = item.title
            prompt = .rename(item)
        case .newFolder(let moving):
            folderSheet = .new(moving: moving)
        case .editFolderIcon(let folder):
            folderSheet = .edit(folder)
        case .trash(let item):
            prompt = .trash(item)
        case .togglePin(let item):
            let verb = item.isPinned ? "unpin" : "pin"
            attempt("Couldn’t \(verb) “\(item.title)”") { try library.setPinned(item, !item.isPinned) }
        case .toggleArchive(let item):
            let verb = item.isArchived ? "unarchive" : "archive"
            attempt("Couldn’t \(verb) “\(item.title)”") { try library.setArchived(item, !item.isArchived) }
        case .move(let item, let folder):
            attempt("Couldn’t move “\(item.title)”") { follow(item, to: try library.move(item, to: folder)) }
        case .renameFolder(let folder):
            promptText = folder.name
            prompt = .renameFolder(folder)
        case .trashFolder(let folder):
            do {
                let contents = try LibraryOperations.inspect(folder)
                prompt = contents.isSafeToTrash
                    ? .trashFolder(folder, entries: contents.entryCount)
                    : .folderNeedsReview(folder, names: contents.unmanaged)
            } catch {
                prompt = .failure(title: "Couldn’t check the folder “\(folder.name)”", reason: error.localizedDescription)
            }
        }
    }

    private func commit(_ prompt: LibraryPrompt) {
        switch prompt {
        case .rename(let item):
            attempt("Couldn’t rename “\(item.title)”") { follow(item, to: try library.rename(item, to: promptText)) }
        case .trash(let item):
            attempt("Couldn’t move “\(item.title)” to the Trash") {
                try library.trash(item)
                if player.itemID == item.id { player.stop() }
                if selection?.transcriptID == item.id { showNewTranscription() }
            }
        case .renameFolder(let folder):
            attempt("Couldn’t rename the folder “\(folder.name)”") {
                let renamed = try library.renameFolder(folder, to: promptText)
                followFolder(folder, to: renamed)
            }
        case .trashFolder(let folder, _):
            attempt("Couldn’t move the folder “\(folder.name)” to the Trash") {
                let inside = selection?.transcriptID?.hasPrefix(folder.url.libraryKey + "/") == true
                try library.trashFolder(folder)
                if inside { player.stop(); showNewTranscription() }
            }
        case .folderNeedsReview(let folder, _):
            NSWorkspace.shared.activateFileViewerSelecting([folder.url])
        case .discardUnsaved(let job):
            queue.dismiss(job)
        case .trashRecording(let input):
            attempt("Couldn’t move “\(input.name)” to the Trash") {
                try queue.trashRecording(input)
                refreshLibrary(recheckFolder: false)
            }
        case .failure:
            break
        }
    }

    private func finishFolderSheet(_ request: FolderSheetRequest, name: String, icon: FolderIcon?) {
        switch request {
        case .new(let moving):
            attempt("Couldn’t create the folder") {
                let folder = try library.createFolder(named: name)
                library.setIcon(icon, for: folder)
                if let moving { follow(moving, to: try library.move(moving, to: folder)) }
            }
        case .edit(let folder):
            library.setIcon(icon, for: folder)
        }
    }

    private func attempt(_ title: String, _ work: () throws -> Void) {
        do { try work() } catch {
            // Called from an alert's button, the alert clears `prompt` after the action
            // returns, so the failure is shown on the next turn of the run loop (LTR-91).
            let failure = LibraryPrompt.failure(title: title, reason: error.localizedDescription)
            Task { @MainActor in prompt = failure }
        }
    }

    // A folder was renamed: an open transcript inside it follows to its new path.
    private func followFolder(_ old: LibraryFolder, to new: LibraryFolder) {
        if selectedFolder == old.id { selectedFolder = new.id }
        let oldPath = old.url.libraryKey
        guard let current = selection, let id = current.transcriptID, id.hasPrefix(oldPath + "/") else { return }
        if player.itemID == id { player.stop() }
        selection = current.replacingTranscript(with: new.url.libraryKey + String(id.dropFirst(oldPath.count)))
    }

    // A renamed or moved transcript keeps its place in the sidebar and in the
    // queue; its audio is reloaded from the new path at the same position, playing
    // or paused as it was (AudioReviewPlayer.carryOver).
    private func follow(_ old: LibraryTranscript, to new: LibraryTranscript) {
        guard let current = selection, current.transcriptID == old.id else { return }
        player.carryOver(from: old.id, to: new.id)
        selection = current.replacingTranscript(with: new.id)
    }

    private func showNewTranscription() {
        selection = .newTranscription
    }

    // The sidebar's own selection goes through the same rule; moves made by the
    // app (an automatic open, a vanished item) do not.
    private var sidebarSelection: Binding<SidebarSelection?> {
        Binding(
            get: {
                _ = sidebarRefresh
                if let id = selectedFolder, library.folders.contains(where: { $0.id == id }) { return .folder(id) }
                return selection
            },
            set: { newValue in
                if case .folder(let id)? = newValue {
                    selectedFolder = id
                    return
                }
                // A Command-click on the selected folder keeps it selected.
                if newValue == nil, selectedFolder != nil {
                    sidebarRefresh += 1
                    return
                }
                selectedFolder = nil
                // A Command-click on the selected row asks the List to deselect it: there is always a selection.
                // The selection did not change, so the List is told to show it again.
                guard let chosen = SidebarSelectionRule.next(current: selection, proposed: newValue) else { return }
                if newValue == nil { sidebarRefresh += 1 }
                userSelects(chosen)
            })
    }

    // A move the user made: a job finishing later must not take the window elsewhere.
    private func userSelects(_ chosen: SidebarSelection) {
        if chosen != selection { autoOpen.userNavigated() }
        selection = chosen
    }

    // Opens the transcript of this window's settled request once the library lists it.
    private func openFinishedTranscript() {
        let listed = Set(library.items.map(\.id))
        guard let url = autoOpen.transcriptToOpen(isQuiet: queue.isQuiet, isListed: { listed.contains($0.libraryKey) }) else { return }
        selection = .transcript(url.libraryKey)
    }

    // The native title bar says where the user is.
    private var contextTitle: String {
        switch selection {
        case .newTranscription, nil: return "New Transcription"
        case .folder: return "Library"
        case .pinned: return "Library / Pinned"
        case .transcript:
            guard let item = selectedTranscript else { return "Library" }
            if item.isArchived { return "Library / Archive" }
            return "Library / " + (item.group?.lastPathComponent ?? "Recent")
        }
    }

    // ⌘B in the menu reaches this window's recorder only while Mark is available.
    private var bookmarkCommand: WindowAction? {
        guard recorder.canMark else { return nil }
        let recorder = recorder
        return WindowAction(window: windowID) { recorder.addBookmark() }
    }

    private var processingActions: ProcessingActions {
        ProcessingActions(
            save: { job in
                if case .complete(let transcript, _) = job.state { saveTranscript(transcript, for: job) }
            },
            copy: { copyMarkdown(for: $0) },
            retry: { job in
                // The output folder may have gone since; say so instead of failing again.
                guard destination.isReady || destination.choose() else {
                    notice = "Choose an output folder to retry."
                    showNewTranscription()
                    return
                }
                queue.retry(job)
            },
            dismiss: { job in
                if case .complete = job.state, job.savedTranscriptURL == nil {
                    prompt = .discardUnsaved(job)
                } else {
                    queue.dismiss(job)
                }
            },
            cancel: { queue.cancel($0) }
        )
    }

    private func markOpened(_ selection: SidebarSelection?) {
        guard let id = selection?.transcriptID,
              let item = library.items.first(where: { $0.id == id }), item.isNew else { return }
        try? library.markOpened(item)
    }

    private func selectionStillExists() {
        switch selection {
        case .pinned(let id), .transcript(let id):
            // Keep the highlight on a row that exists: a pinned entry that was unpinned
            // or archived leaves Pinned; a loose entry that was pinned leaves Recent.
            guard let item = library.items.first(where: { $0.id == id }) else {
                selection = .newTranscription
                return
            }
            let inPinned = item.isPinned && !item.isArchived
            let hasListRow = item.isArchived || item.group != nil || !item.isPinned
            if case .pinned = selection, !inPinned { selection = .transcript(id) }
            if case .transcript = selection, !hasListRow { selection = .pinned(id) }
        default:
            break
        }
    }

    // New Transcription and a live job show the queue; a transcript opens inline.
    @ViewBuilder
    private var detail: some View {
        if let id = selection?.transcriptID, let item = library.items.first(where: { $0.id == id }) {
            TranscriptReviewView(item: item, player: player)
        } else {
            content
        }
    }

    // New Transcription is one composer: mark and tagline above one surface, the
    // drop area on top and a compact record toolbar below it (LTR-55). Heights come
    // from the content. The work itself is listed in the sidebar's Processing section.
    private var content: some View {
        VStack(spacing: 20) {
            VStack(spacing: 12) {
                BrandMark()
                BrandLine()
            }

            VStack(spacing: 0) {
                importZone
                Theme.rule.frame(height: 1).accessibilityHidden(true)
                recordBar
                    .background(Theme.raised)
            }
            .surface()
            .frame(maxWidth: 480)

            // Beside the drop area and while recording it keeps a line for the bookmark
            // confirmation, so neither Record nor the first bookmark moves anything (LTR-95).
            // The taller language question shows only real messages, to fit the minimum height.
            if queue.pending.isEmpty || !recorder.isIdle || hasMessages {
                messages(alignment: .center)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 560, maxHeight: .infinity)
        // Less vertical padding, so the footer stays in view at the minimum height.
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
    }

    private var hasMessages: Bool {
        recorder.silenceWarning != nil || recorder.lastBookmark != nil || recorder.interruption != nil || recorder.error != nil || recorder.unsavedRecording != nil || notice != nil
    }

    // Recorder messages and the notice read as one group below the inputs.
    private func messages(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            recorderMessages

            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // The drop area and file picker, or, while an input waits for its language,
    // that question in the same place (LTR-72).
    @ViewBuilder
    private var importZone: some View {
        if let input = queue.pending.first {
            pendingZone(input)
        } else {
            dropZone
        }
    }

    private var importBackground: AnyShapeStyle {
        isTargeted ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Theme.recessed)
    }

    // The drop target is also the file picker.
    private var dropZone: some View {
        Button(action: chooseFiles) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
                    .accessibilityHidden(true)
                Text(isTargeted ? "Drop to add" : "Drop media here")
                    .font(.headline)
                Text("or click to choose files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("⌘V pastes a media file")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Hidden, not removed, under the waveform: the card keeps its size (LTR-98).
            .opacity(showsWaveform ? 0 : 1)
            .padding(.vertical, 20)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(importBackground)
            .contentShape(Rectangle())
        }
        // The system ring is drawn on the button's rectangle and would stick out
        // past the surface's rounded corners, so the zone draws it on its own shape.
        .focusEffectDisabled()
        .focused($isImportZoneFocused)
        .overlay {
            if isImportZoneFocused {
                UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(!recorder.isIdle)
        // Outside the disabled button, so it is not dimmed with it.
        .overlay {
            if showsWaveform {
                LiveWaveform(recorder: recorder)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Choose files")
        .accessibilityHint("Or drop media, or press Command V to paste a media file")
    }

    // Which input waits, and one menu whose choice starts it: no language is
    // preselected and there is no Start button. Drops and ⌘V still add more.
    private func pendingZone(_ input: PendingInput) -> some View {
        VStack(spacing: 6) {
            Text("Which language is spoken in")
                .font(.caption)
                .foregroundStyle(.secondary)
            // Two lines: a recording is told apart by the time in its long name.
            Text(input.name)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(input.name)
            if input.recording != nil {
                Text("Saved in your library folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Static text: VoiceOver reads it, and it adds no Tab stop.
            Text("Engine: \(engine.title)")
                .font(.caption)
                .foregroundStyle(.secondary)

            // The stored state, for drawing. Admission checks the files themselves.
            let needsModel = !engine.canStartJob(whisperInstalled: WhisperModelStore.shared.isInstalled)
            if needsModel {
                HStack(spacing: 6) {
                    Text("Whisper Large V3 Turbo isn’t installed.")
                        .foregroundStyle(.secondary)
                    Button("Open Settings › Models") {
                        settingsPage = .models
                        openSettings()
                    }
                    .buttonStyle(.link)
                }
                .font(.caption)
            }

            // Prominent like Home: this is the one thing to do here. A recent language
            // is listed once, under Recent. Only languages the chosen engine supports.
            Menu("Choose Language") {
                let usable = { (language: TranscriptionLanguage) in
                    engine == .appleSpeech || WhisperTranscriptionService.supports(language)
                }
                let recent = queue.recentLanguages.filter(usable)
                let others = TranscriptionLanguage.byTitle.filter { !recent.contains($0) && usable($0) }
                if recent.isEmpty {
                    languageButtons(others, for: input)
                } else {
                    Section("Recent") { languageButtons(recent, for: input) }
                    Section("All Languages") { languageButtons(others, for: input) }
                }
            }
            .menuStyle(.button)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 10))   // Home's shape
            .controlSize(.large)
            .fixedSize()
            .padding(.vertical, 2)
            .accessibilityLabel("Choose the language spoken in \(input.name)")
            .disabled(needsModel)

            HStack(spacing: 10) {
                Button("Remove") {
                    attempt("“\(input.name)” will be offered again next time") { try queue.discard(input) }
                }
                .help(input.recording != nil
                      ? "Don’t transcribe it. The recording stays in your library folder and isn’t offered again."
                      : "Don’t transcribe it. The original is not changed.")
                if input.recording != nil {
                    Button("Move to Trash…") { prompt = .trashRecording(input) }
                        .help("Move the recording’s folder to the Trash. You can restore it from the Trash.")
                }
                Button("Add Files…", action: chooseFiles)
                if queue.pending.count > 1 {
                    Text("\(queue.pending.count - 1) more waiting")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(importBackground)
    }

    private func languageButtons(_ languages: [TranscriptionLanguage], for input: PendingInput) -> some View {
        ForEach(languages) { language in
            Button(language.title) { start(input, in: language) }
        }
    }

    // Record is one more input: the finished recording is saved to the output
    // folder and then queued exactly like a dropped file. The choice is made
    // inline; nothing is captured or requested before Record.
    // One row: the label, the sources together, Record apart at the trailing edge.
    private var recordBar: some View {
        HStack(spacing: 12) {
            Text(isRecording ? "Recording" : "Record audio")
                .font(.headline)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Group {
                if recorder.isIdle {
                    HStack(spacing: 8) {
                        // Its own width, up to 200: a longer name truncates.
                        appPicker
                            .frame(maxWidth: 200)
                            .fixedSize()
                        micToggle
                        Spacer(minLength: 8)
                        recordButton
                    }
                } else {
                    recordingStatus
                }
            }
            // The picker's height, so the row keeps its size while starting, recording and saving.
            .frame(minHeight: 24)
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var isRecording: Bool {
        if case .recording = recorder.state { true } else { false }
    }

    private var showsWaveform: Bool { showsLiveWaveform && isRecording }

    private var appPicker: some View {
        Picker("App audio", selection: $recorder.selectedAppID) {
            Text("No app audio").tag(String?.none)
            Divider()
            ForEach(recorder.apps) { app in
                Text(app.name).tag(String?.some(app.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        // The full name of a selected app, which the picker may truncate.
        .help(recorder.apps.first { $0.id == recorder.selectedAppID }?.name ?? "")
    }

    private var micToggle: some View {
        Toggle("Mic", isOn: $recorder.includesMicrophone)
            .toggleStyle(.checkbox)
            .fixedSize()
            .accessibilityLabel("Include microphone")
    }

    // No ready folder while running work uses it: choose() refuses its panel,
    // so Record or Transcribe would silently do nothing. The footer says why.
    private var folderBlocked: Bool { !destination.isReady && !destination.canChangeFolder }
    private static let folderBlockedNotice = "The output folder is unavailable. Choose another one when the running work finishes."

    private var recordButton: some View {
        Button("Record", action: startRecording)
            .disabled(!recorder.canRecord || folderBlocked || destination.isRecording)
            .help(destination.isRecording ? "Another window is recording." : "")
    }

    // Starts from the visible selection; the app list is kept current by the
    // launch and termination notifications.
    private func startRecording() {
        Task {
            await recorder.record(to: destination) { addRecording($0, startedAt: $1) }
            // record() refreshes the folder first. If it vanished while a
            // transcription or recording runs, choose() refuses its panel and nothing starts.
            if recorder.isIdle && recorder.error == nil && folderBlocked {
                notice = Self.folderBlockedNotice
            }
        }
    }

    // The composer's record toolbar while recording; the sidebar shows a compact form
    // only while another view is shown (LTR-95).
    @ViewBuilder
    private var recordingStatus: some View {
        switch recorder.state {
        case .idle:
            EmptyView()
        case .starting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Starting…")
                    .foregroundStyle(.secondary)
            }
        case .recording(let since):
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                // The header says Recording. The source gives way first; the
                // time and Stop always fit the sidebar.
                Text(recorder.recordingLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(since, style: .timer)
                    .font(.body.monospacedDigit())
                    .fixedSize()
                // One Mark control (LTR-36); ⌘B is the Add Bookmark menu command.
                Button {
                    recorder.addBookmark()
                } label: {
                    recordingButtonLabel {
                        HStack(spacing: 3) {
                            Image(systemName: recorder.lastBookmark == nil ? "bookmark" : "bookmark.fill")
                            if let count = recorder.bookmarks?.bookmarks.count, count > 0 {
                                Text("\(count)").monospacedDigit()
                            }
                        }
                    }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(!recorder.canMark)
                .help("Add Bookmark (⌘B)")
                .accessibilityLabel("Add Bookmark")
                .accessibilityValue(recorder.lastBookmark?.label ?? "")
                Button {
                    Task { await recorder.stop() }
                } label: {
                    recordingButtonLabel { Image(systemName: "stop.fill") }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .help("Stop Recording")
                .accessibilityLabel("Stop Recording")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recording")
        case .finishing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Saving recording…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // Bookmark and Stop share one size: each label lies over the widest Bookmark
    // label (count 99), centred (LTR-95).
    private func recordingButtonLabel(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            HStack(spacing: 3) {
                Image(systemName: "bookmark.fill")
                Text("99").monospacedDigit()
            }
            .hidden()
            content()
        }
    }

    // The sidebar's compact status while another view is shown (LTR-95): the dot and
    // time lead back to New Transcription, Stop is the composer's Stop.
    @ViewBuilder
    private var sidebarRecordingStatus: some View {
        if case .recording(let since) = recorder.state {
            HStack(spacing: 6) {
                Button { sidebarSelection.wrappedValue = .newTranscription } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.red)
                        Text(since, style: .timer)
                            .monospacedDigit()
                            .fixedSize()
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show New Transcription")
                .accessibilityLabel("Show New Transcription")
                Button {
                    Task { await recorder.stop() }
                } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Stop Recording")
                .accessibilityLabel("Stop Recording")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recording")
        } else {
            recordingStatus
        }
    }

    @ViewBuilder
    private var recorderMessages: some View {
        // First and always there (blank until a bookmark), so it never moves the surface.
        Text(recorder.lastBookmark?.label ?? " ")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(recorder.lastBookmark == nil)

        if let warning = recorder.silenceWarning {
            Text(warning)
                .font(.caption)
                .foregroundStyle(.orange)
        }

        if let interruption = recorder.interruption {
            Text(interruption)
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }

        if let error = recorder.error {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }

        if recorder.unsavedRecording != nil {
            Button("Choose Folder and Save Recording…") {
                recorder.chooseFolderAndSave()
            }
            .controlSize(.small)
            .disabled(!destination.canChangeFolder)
        }
    }

    // The recording was saved as an entry folder holding its audio; once its language
    // is chosen, the transcript is written into that same folder. Until then (and if
    // the app quits first) the audio stays there, an entry the library skips.
    private func addRecording(_ url: URL, startedAt: Date) {
        _ = addInput([url], recording: (url.deletingLastPathComponent(), startedAt))
    }

    // Same path as a drop; the panel offers only the extensions a drop accepts.
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        _ = addInput(panel.urls)
    }

    // Status, not controls: the destination reads quietly here, and preferences
    // live in Settings. The language belongs to each input (LTR-72), not here.
    private var footer: some View {
        HStack(spacing: 16) {
            destinationStatus

            Spacer()

            // Opens the same window as Settings… in the app menu and ⌘,. Never
            // disabled: the controls inside lock themselves while work runs.
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var folderLockReason: String {
        destination.isRecording ? "The output folder can’t change while recording."
                                : "The output folder can’t change while the queue is running."
    }

    private var destinationStatus: some View {
        HStack(spacing: 6) {
            switch destination.status {
            case .none:
                Button("Choose an output folder…") {
                    destination.choose()
                }
                .buttonStyle(.link)
                .disabled(!destination.canChangeFolder)
            case .ready(let url):
                let path = url.path(percentEncoded: false)
                Button {
                    destination.choose()
                } label: {
                    Text("Saves to \(url.lastPathComponent)…")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
                .disabled(!destination.canChangeFolder)
                .help(destination.canChangeFolder ? "\(path)\nClick to choose another folder." : "\(path)\n\(folderLockReason)")
                .accessibilityValue(path)
                .accessibilityHint(destination.canChangeFolder ? "Chooses another output folder." : folderLockReason)
                .contextMenu {
                    // Reveal never changes the destination, so it stays available while locked.
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            case .unavailable(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") {
                    destination.choose()
                }
                .buttonStyle(.link)
                .disabled(!destination.canChangeFolder)
            }
        }
    }

    // The one way inputs reach the queue (drop, ⌘V, the file panel, a saved
    // recording). Supported local files wait, in order, for their
    // language on New Transcription; nothing starts here. Anything unsupported is
    // reported with the reason and not added.
    @discardableResult
    private func addInput(_ urls: [URL], recording: (folder: URL, startedAt: Date)? = nil) -> Bool {
        notice = nil
        var sources: [JobSource] = []
        for url in urls {
            // Web links are not taken (doc-3 Addendum 14): local media only.
            guard url.isFileURL else {
                notice = "Links aren’t supported. Drop an MP4, MOV, M4A, MP3 or WAV file."
                continue
            }
            guard supportedExtensions.contains(url.pathExtension.lowercased()) else {
                notice = "Not supported. Drop an MP4, MOV, M4A, MP3 or WAV file."
                continue
            }
            sources.append(.file(url))
        }
        // The notice and the language choice live on the input surface.
        showNewTranscription()
        guard !sources.isEmpty else { return false }

        // No usable output folder yet: ask once; cancelling adds nothing.
        guard destination.isReady || destination.choose() else {
            notice = folderBlocked ? Self.folderBlockedNotice : "Choose an output folder to start transcribing."
            return false
        }

        for source in sources { queue.stage(source, recording: recording) }
        return true
    }

    // The language was chosen for this input: it becomes a job and starts, or waits
    // for the jobs before it. This window opens the transcript when the request settles.
    private func start(_ input: PendingInput, in language: TranscriptionLanguage) {
        guard let job = queue.start(input, language: language, requester: windowID) else { return }
        // Armed only for a job that exists; the runner cannot save before this returns.
        autoOpen.languageChosen()
        if case .file(let url) = job.source {
            Task { job.mediaInfo = await loadMediaInfo(for: url) }
        }
    }

    private func pasteFromClipboard() {
        let pasteboard = NSPasteboard.general
        var urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        if urls.isEmpty, let text = pasteboard.string(forType: .string) {
            urls = text.split(whereSeparator: \.isWhitespace)
                .compactMap { URL(string: String($0)) }
                .filter { ["http", "https"].contains($0.scheme?.lowercased()) }
        }
        guard !urls.isEmpty else {
            notice = "Nothing to paste. Copy a media file first."
            showNewTranscription()
            return
        }
        addInput(urls)
    }

    private func loadMediaInfo(for url: URL) async -> MediaInfo {
        let asset = AVURLAsset(url: url)

        let duration: CMTime

        do {
            duration = try await asset.load(.duration)
        } catch {
            duration = .zero
        }

        let seconds = max(0, CMTimeGetSeconds(duration))

        let resourceValues = try? url.resourceValues(
            forKeys: [.fileSizeKey]
        )

        let bytes = resourceValues?.fileSize ?? 0

        return MediaInfo(
            type: url.pathExtension.uppercased(),
            duration: formatDuration(seconds),
            fileSize: ByteCountFormatter.string(
                fromByteCount: Int64(bytes),
                countStyle: .file
            )
        )
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite else {
            return "Unknown duration"
        }

        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(
                format: "%d:%02d:%02d",
                hours,
                minutes,
                seconds
            )
        }

        return String(
            format: "%d:%02d",
            minutes,
            seconds
        )
    }

    // Read-only: puts the job's Markdown on the pasteboard, without its YAML
    // frontmatter (LTR-37). The result tells the row whether it may show "Copied".
    private static let copyFailedNotice = "Could not copy the transcript to the clipboard."

    private func copyMarkdown(for job: TranscriptionJob) -> Bool {
        guard case .complete(let transcript, _) = job.state else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(TranscriptMarkdown.withoutFrontmatter(job.markdown(for: transcript)), forType: .string) else {
            notice = Self.copyFailedNotice
            return false
        }
        // A success clears only this action's own earlier error, never another notice.
        if notice == Self.copyFailedNotice { notice = nil }
        return true
    }

    private func saveTranscript(_ transcript: Transcript, for job: TranscriptionJob) {
        let panel = NSSavePanel()
        guard let markdownType = UTType(filenameExtension: "md") else {
            notice = "Markdown files are not supported on this Mac."
            return
        }

        panel.allowedContentTypes = [markdownType]
        panel.nameFieldStringValue = "\(transcript.sourceURL.deletingPathExtension().lastPathComponent).md"

        guard panel.runModal() == .OK, let destination = panel.url else {
            return
        }

        do {
            try job.markdown(for: transcript).write(
                to: destination,
                atomically: true,
                encoding: .utf8
            )
            job.savedTranscriptURL = destination
            queue.dismiss(job)   // saved by hand: the slot is free again
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            notice = nil
        } catch {
            job.savedTranscriptURL = nil
            notice = error.localizedDescription
        }
    }
}

// The drop area while recording (LTR-98): each source as a thin flowing line that
// rolls from right to left, settles on the baseline at both edges and fades toward
// the left. Microphone and app audio are metered apart; with both, the microphone is
// wine and app audio taupe, with a small legend. It exists only while shown, so its
// sampling task stops with it: idle, toggle off, or a transcript open instead.
private struct LiveWaveform: View {
    let recorder: Recorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var microphone = LevelHistory(capacity: 48)
    @State private var app = LevelHistory(capacity: 48)
    @State private var phase = 0.0

    private struct Line {
        let values: [Float]
        let color: Color
        let width: CGFloat
        let cycles: Double
        let phase: Double
        let echoes: [(amplitude: Double, phase: Double)]
    }

    var body: some View {
        let appName = recorder.recordingAppName
        let withMicrophone = recorder.recordingIncludesMicrophone
        let both = appName != nil && withMicrophone
        // One source: one wine line with two echoes. Both: a wine and a taupe line,
        // one echo each, at different cadences so they weave instead of stacking.
        let echoes: [(amplitude: Double, phase: Double)] = both ? [(0.6, 0.9)] : [(0.62, 0.8), (0.38, -1.1)]
        var lines: [Line] = []
        if appName != nil {
            lines.append(Line(values: app.values, color: both ? Theme.secondaryWave : Theme.emphasis, width: both ? 1.5 : 1.75,
                              cycles: both ? 2.3 : 3.1, phase: both ? phase * 0.7 + 1.6 : phase, echoes: echoes))
        }
        if withMicrophone {
            lines.append(Line(values: microphone.values, color: Theme.emphasis, width: 1.75, cycles: 3.1, phase: phase, echoes: echoes))
        }

        return Canvas { context, size in
            for line in lines {
                for echo in line.echoes {
                    Self.stroke(line, amplitude: echo.amplitude, phase: line.phase + echo.phase, width: 0.75, opacity: 0.2, in: &context, size: size)
                }
                Self.stroke(line, amplitude: 1, phase: line.phase, width: line.width, opacity: 1, in: &context, size: size)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .overlay(alignment: .bottomTrailing) {
            if both, let appName {
                HStack(spacing: 10) {
                    legendItem("Mic", color: Theme.emphasis)
                    legendItem(appName, color: Theme.secondaryWave)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }
        }
        // ~18 Hz with a slow drift; with Reduce Motion a 4 Hz step and no drift.
        .task(id: reduceMotion) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 250 : 55))
                let levels = recorder.takeLevels()
                microphone.push(levels.microphone)
                app.push(levels.app)
                if !reduceMotion { phase += 0.12 }
            }
        }
        .accessibilityHidden(true)
    }

    private func legendItem(_ name: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 10, height: 2)
            Text(name).lineLimit(1).truncationMode(.tail)
        }
    }

    // A smooth curve through the sampled wave: quadratic segments between midpoints.
    private static func stroke(_ line: Line, amplitude: Double, phase: Double, width: CGFloat, opacity: Double,
                               in context: inout GraphicsContext, size: CGSize) {
        let middle = size.height / 2
        let steps = 96
        let points = (0...steps).map { step -> CGPoint in
            let t = Double(step) / Double(steps)
            let angle = 2 * .pi * line.cycles * t + phase
            // A second, slower harmonic keeps the carrier from reading as a plain sine.
            let carrier = (sin(angle) + 0.35 * sin(0.53 * angle + 0.7)) / 1.35
            let swing = LiveLevel.envelope(line.values, at: t) * amplitude * 0.92 * middle
            return CGPoint(x: t * size.width, y: middle - swing * carrier)
        }
        var path = Path()
        path.move(to: points[0])
        for index in 1..<points.count - 1 {
            let next = points[index + 1]
            path.addQuadCurve(to: CGPoint(x: (points[index].x + next.x) / 2, y: (points[index].y + next.y) / 2), control: points[index])
        }
        path.addLine(to: points[steps])
        let gradient = Gradient(colors: [line.color.opacity(0.12 * opacity), line.color.opacity(opacity)])
        context.stroke(path, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width * 0.6, y: 0)),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

// The brand mark: the SF Symbol waveform (LTR-55). Static and decorative.
private struct BrandMark: View {
    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 44, weight: .medium))
            .foregroundStyle(.primary)
            // The former mark's height, so the spacing to the headline stays.
            .frame(height: 52)
            .accessibilityHidden(true)
    }
}

// "Voice in. Text out." with the one serif italic word (doc-3 Addendum 15).
private struct BrandLine: View {
    var body: some View {
        Text("Voice in. \(Text("Text").font(.custom("Georgia-Italic", size: 18)).foregroundStyle(Theme.emphasis)) out.")
            .font(.title3.bold())
            .tracking(-0.3)
    }
}

enum TranscriptionLanguage: String, CaseIterable, Identifiable {
    case english = "en-US"
    case dutch = "nl-NL"
    case german = "de-DE"
    case french = "fr-FR"
    case russian = "ru-RU"
    case spanish = "es-ES"
    case italian = "it-IT"
    case portuguese = "pt-BR"
    case turkish = "tr-TR"
    case swedish = "sv-SE"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }

    // The language menu's full list.
    static let byTitle = allCases.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    var title: String {
        switch self {
        case .english: "English"
        case .dutch: "Dutch"
        case .german: "German"
        case .french: "French"
        case .russian: "Russian"
        case .spanish: "Spanish"
        case .italian: "Italian"
        case .portuguese: "Portuguese"
        case .turkish: "Turkish"
        case .swedish: "Swedish"
        }
    }
}


// The alerts of the library actions: a name to type, a Trash confirmation, a failure.
private struct LibraryPromptModifier: ViewModifier {
    @Binding var prompt: LibraryPrompt?
    @Binding var text: String
    let commit: (LibraryPrompt) -> Void

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
                      presenting: prompt) { current in
            switch current {
            case .rename, .renameFolder:
                TextField("Name", text: $text)
                Button("Rename") { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .trash, .trashFolder, .trashRecording:
                Button("Move to Trash", role: .destructive) { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .folderNeedsReview:
                Button("Show in Finder") { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .discardUnsaved:
                Button("Discard Transcript", role: .destructive) { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .failure:
                Button("OK", role: .cancel) {}
            }
        } message: { current in
            Text(message(for: current))
        }
    }

    private var title: String {
        switch prompt {
        case .rename: "Rename Transcript"
        case .renameFolder: "Rename Folder"
        case .trash(let item): "Move “\(item.title)” to the Trash?"
        case .trashFolder(let folder, _): "Move the folder “\(folder.name)” to the Trash?"
        case .folderNeedsReview(let folder, _): "“\(folder.name)” Has Other Files"
        case .discardUnsaved: "Discard the unsaved transcript?"
        case .trashRecording(let input): "Move “\(input.name)” to the Trash?"
        case .failure(let title, _): title
        case nil: ""
        }
    }

    private func message(for prompt: LibraryPrompt) -> String {
        switch prompt {
        case .rename: return "Renames the folder and its Markdown file. The transcript itself is not changed."
        case .renameFolder: return "The transcripts inside keep their names and contents."
        case .trash:
            return "The transcript and its timing data and audio go with it. You can restore it from the Trash."
        case .trashFolder(_, let entries):
            let count = entries == 1 ? "its 1 transcript" : "its \(entries) transcripts"
            return "The folder and \(count), with their timing data and audio, go with it. You can restore it from the Trash."
        case .folderNeedsReview(_, let names):
            let shown = names.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
            let more = names.count > 4 ? " and \(names.count - 4) more" : ""
            return "It contains items LocalScript didn’t create: \(shown)\(more). Nothing was moved. Look through the folder in Finder first."
        case .discardUnsaved(let job):
            return "“\(job.displayName)” was transcribed but not saved. Use Save Transcript… to keep it; dismissing it loses the transcript."
        case .trashRecording:
            return "The recording’s folder and its audio go to the Trash without being transcribed. You can restore it from the Trash."
        case .failure(_, let reason): return reason
        }
    }
}

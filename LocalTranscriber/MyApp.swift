import SwiftUI

@main struct MyApp: App {
    init() {
        // One destination and one queue for the whole app, whatever windows exist.
        let destination = OutputDestination()
        _destination = State(initialValue: destination)
        _queue = State(initialValue: BatchQueue(destination: destination))

        // Nothing is running yet, so anything in the acquisition directory is
        // left over from a crashed or killed run. Children are also terminated
        // on a normal quit.
        AppAppearance.apply()
        QuitGuard.destination = destination
        YouTubeAcquirer.sweepStaleDirectories()
        // Likewise for video audio exports; a staged recording is recovered instead
        // (RecordingRecovery, run once launching has finished, LTR-81).
        TranscriptionService.sweepStaleExports()
        RecordingRecovery.collectLeftovers()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            HelperProcess.terminateAll()
        }
    }

    // One output folder for all windows and Settings (see OutputDestination).
    @State private var destination: OutputDestination
    // The one transcription queue: every window shows and feeds it, and a closed
    // window does not take its work with it. Not kept across quitting the app.
    @State private var queue: BatchQueue
    // The page the Settings window shows; a window's guidance can open Models.
    @State private var settingsPage = SettingsPage.general

    // Cmd+Q and Quit in the Dock go through the delegate's applicationShouldTerminate.
    @NSApplicationDelegateAdaptor(QuitGuard.self) private var quitGuard

    @FocusedValue(\.pasteLinks) private var pasteLinks
    @FocusedValue(\.addBookmark) private var addBookmark
    @FocusedValue(\.refreshTranscripts) private var refreshTranscripts
    @FocusedValue(\.libraryCommands) private var library

    var body: some Scene {
        WindowGroup {
            ContentView(destination: destination, queue: queue, settingsPage: $settingsPage)
        }
        // The compact title bar shows the window's context (ContentView.contextTitle).
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            // The standard Paste would be disabled almost everywhere and swallow
            // ⌘V. This Paste adds a copied YouTube link or media file, except in a
            // text field being edited (Review's search, a rename), which gets the
            // ordinary text Paste, Cut and Select All. Copy works for selectable text.
            // A numbered bookmark at this instant of the window's recording (LTR-36).
            CommandGroup(after: .newItem) {
                Button("Add Bookmark") { addBookmark?() }
                    .keyboardShortcut("b")
                    .disabled(addBookmark == nil)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Cut") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x")

                Button("Copy") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c")

                Button("Paste") {
                    if Self.isEditingText {
                        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                    } else {
                        pasteLinks?()
                    }
                }
                .keyboardShortcut("v")
                .disabled(pasteLinks == nil)

                Button("Select All") {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("a")
            }

            // Looks for transcripts in the output folder again (also automatic
            // on launch, folder change, save and app activation, and in the
            // sidebar's Transcripts context menu).
            CommandGroup(after: .toolbar) {
                Button("Refresh Transcripts") { refreshTranscripts?() }
                    .keyboardShortcut("r")
                    .disabled(refreshTranscripts == nil)
            }

            // The library actions for the open transcript, for keyboard use; the
            // sidebar's context menu offers the same.
            CommandMenu("Transcript") {
                let item = library?.selected.flatMap { $0.isManaged ? $0 : nil }
                Button("Rename…") { item.map { library?.request(.rename($0)) } }
                    .disabled(item == nil)
                Button(item?.isPinned == true ? "Unpin" : "Pin") { item.map { library?.request(.togglePin($0)) } }
                    .disabled(item == nil)
                Button(item?.isArchived == true ? "Unarchive" : "Archive") { item.map { library?.request(.toggleArchive($0)) } }
                    .disabled(item == nil)
                Divider()
                Button("New Folder…") { library?.request(.newFolder(moving: nil)) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(library?.canCreateFolder != true)
                Divider()
                Button("Move to Trash…") { item.map { library?.request(.trash($0)) } }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(item == nil)
            }

            #if DEBUG
            WhisperDeveloperMenu()
            #endif
        }

        // The app menu's Settings… item and ⌘, come with this scene; the footer
        // entry opens the same window.
        Settings {
            SettingsView(destination: destination, page: $settingsPage)
        }
    }

    // A text field has keyboard focus: its field editor is the key window's first responder.
    private static var isEditingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
    }
}

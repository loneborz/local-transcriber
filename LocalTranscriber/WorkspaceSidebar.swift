import AppKit
import SwiftUI

// What the sidebar has selected. New Transcription and an In progress job both
// show the queue; a transcript shows the Review view. A pinned transcript is
// listed twice (Pinned and its folder): the two rows are one transcript, and
// `.pinned` only says which row carries the highlight. A folder row can be
// selected too (LTR-93), but only in the sidebar: the detail pane keeps showing
// what it showed (ContentView keeps that apart from the folder highlight).
enum SidebarSelection: Hashable {
    case newTranscription
    case transcript(LibraryTranscript.ID)
    case pinned(LibraryTranscript.ID)
    case folder(LibraryFolder.ID)

    var transcriptID: LibraryTranscript.ID? {
        switch self {
        case .transcript(let id), .pinned(let id): id
        case .newTranscription, .folder: nil
        }
    }

    // The same kind of row for another transcript (after a rename or move).
    func replacingTranscript(with id: LibraryTranscript.ID) -> SidebarSelection {
        if case .pinned = self { .pinned(id) } else { .transcript(id) }
    }
}

// What a menu, a key or the Transcript menu asks the library to do. The window
// carries it out (it owns the prompts, the selection and the player).
enum LibraryRequest {
    case rename(LibraryTranscript)
    case togglePin(LibraryTranscript)
    case toggleArchive(LibraryTranscript)
    // `nil` moves the entry out of its folder, to the top level.
    case move(LibraryTranscript, to: LibraryFolder?)
    case newFolder(moving: LibraryTranscript?)
    case trash(LibraryTranscript)
    case renameFolder(LibraryFolder)
    case editFolderIcon(LibraryFolder)
    case trashFolder(LibraryFolder)
}

// What the Transcript menu can act on: the open transcript, if any. Equal when the
// menu would show the same, from the same window; `request` is left out, like
// WindowAction's closure (LTR-68).
struct LibraryCommands: Equatable {
    var window: UUID
    var selected: LibraryTranscript?
    var canCreateFolder: Bool
    var request: (LibraryRequest) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.window == b.window && a.selected == b.selected && a.canCreateFolder == b.canCreateFolder
    }
}

// One sidebar for the live queue and the saved transcripts (doc-3). Native list
// and sidebar styling; sentence-case section headers; no custom selection colour.
// Library: Pinned, Folders (real folders), Recent (not in a folder), Archive.
struct WorkspaceSidebar: View {
    let queue: BatchQueue
    let jobs: [TranscriptionJob]
    let processing: ProcessingActions
    // While this window records: a quiet dot on Transcribe, and, while another view is
    // shown, a compact status with Stop (LTR-95; the full controls are in the composer).
    let isRecording: Bool
    let recordingBanner: AnyView?
    let library: LibraryStore
    let destination: OutputDestination.Status
    @Binding var selection: SidebarSelection?
    let onRefresh: () -> Void
    let onRequest: (LibraryRequest) -> Void

    // Folders the user closed or opened, by path, kept across launches (LTR-93). Any
    // other folder is open when it holds transcripts and closed when it is empty.
    @State private var collapsedFolders = Set(UserDefaults.standard.stringArray(forKey: Self.collapsedFoldersKey) ?? [])
    @State private var expandedFolders = Set(UserDefaults.standard.stringArray(forKey: Self.expandedFoldersKey) ?? [])
    static let collapsedFoldersKey = "sidebarCollapsedFolders"
    static let expandedFoldersKey = "sidebarExpandedFolders"
    // Folder icons (LTR-94), stored in the app's preferences; any window's change shows here.
    @AppStorage(FolderIconStore.defaultsKey) private var iconData = Data()
    @State private var archiveExpanded = false
    // The folder a drag is currently over, for the quiet highlight.
    @State private var dropTarget: String?

    var body: some View {
        let sections = library.sections
        List(selection: $selection) {
            // The New Transcription workspace, as a row: the List selects it while
            // that workspace is shown, and choosing it goes through the same rule.
            TranscribeRow(isActive: selection == .newTranscription, isRecording: isRecording)
                .tag(SidebarSelection.newTranscription)

            if let recordingBanner {
                Section("Recording") {
                    recordingBanner.selectionDisabled()
                }
            }

            if !jobs.isEmpty {
                ProcessingSection(queue: queue, jobs: jobs, actions: processing)
            }

            if !sections.pinned.isEmpty {
                Section("Pinned") {
                    ForEach(sections.pinned) { item in
                        row(item, showsFolder: true, tag: .pinned(item.id))
                    }
                }
            }

            if !sections.recent.isEmpty || library.items.isEmpty && sections.folders.isEmpty {
                Section {
                    if library.items.isEmpty {
                        Text(emptyMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .selectionDisabled()
                            .contextMenu { refreshMenu }
                    } else {
                        ForEach(sections.recent) { row($0, showsFolder: false, tag: .transcript($0.id)) }
                    }
                } header: {
                    // A header's menu covers only the header, so the rows carry it too.
                    Text("Recent")
                        .contextMenu { refreshMenu }
                }
            }

            // Also without folders, so New Folder stays one click away.
            if !sections.folders.isEmpty || canAddFolder {
                Section {
                    ForEach(sections.folders, id: \.folder.id) { folderRow($0) }
                } header: {
                    // The section's action at the trailing edge, quiet like the header (LTR-96).
                    HStack(spacing: 8) {
                        Text("Folders")
                        Spacer(minLength: 0)
                        Button { onRequest(.newFolder(moving: nil)) } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                // A 24 pt target around the small symbol.
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("New Folder")
                        .accessibilityLabel("New Folder")
                    }
                    // The sidebar reads a section header as one heading, so the button is also
                    // offered as the heading's action (and as File › New Folder…, ⇧⌘N).
                    .accessibilityAction(named: "New Folder") { onRequest(.newFolder(moving: nil)) }
                }
            }

            if !sections.archived.isEmpty {
                Section("Archive", isExpanded: $archiveExpanded) {
                    ForEach(sections.archived) { row($0, showsFolder: true, tag: .transcript($0.id)) }
                }
            }
        }
        .listStyle(.sidebar)
        // One warm ground for both appearances (see Theme.sidebar).
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .accessibilityLabel("Transcription sidebar")
        // isTargeted is not always told when a drag ends away from its target (a drop beside
        // the row, a cancel), so the highlight also ends once no mouse button is down.
        .task(id: dropTarget) {
            while dropTarget != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                if NSEvent.pressedMouseButtons == 0 { dropTarget = nil }
            }
        }
        // The Delete key asks to move the selected transcript to the Trash.
        .onChange(of: collapsedFolders) { _, folders in
            UserDefaults.standard.set(folders.sorted(), forKey: Self.collapsedFoldersKey)
        }
        .onChange(of: expandedFolders) { _, folders in
            UserDefaults.standard.set(folders.sorted(), forKey: Self.expandedFoldersKey)
        }
        .onDeleteCommand {
            if let id = selection?.transcriptID,
               let item = library.items.first(where: { $0.id == id }), item.isManaged {
                onRequest(.trash(item))
            }
        }
    }

    private var canAddFolder: Bool {
        if case .ready = destination { true } else { false }
    }

    @ViewBuilder
    private func row(_ item: LibraryTranscript, showsFolder: Bool, tag: SidebarSelection) -> some View {
        let base = SidebarTranscriptRow(item: item, showsFolder: showsFolder)
            .tag(tag)
            .contextMenu { entryMenu(item) }
        // The entry's id (its path) is the payload. Legacy v0.6 layouts are never
        // changed by the app, so they are not draggable.
        // A small title-only preview: the default one is the whole row (selection blue
        // included), which covers the folders it is being dragged over.
        if item.isManaged {
            base.draggable(item.id) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        } else { base }
    }

    // The whole row is one target (LTR-93): the chevron selects the folder and opens or
    // closes it at once; a click on the icon or name selects an unselected folder and
    // leaves it as it is, and opens or closes the selected one (so a double-click
    // on an unselected folder toggles it too).
    private func folderRow(_ group: LibrarySections.Group) -> some View {
        let id = group.folder.id
        let isOpen = expandedFolders.contains(id) || !collapsedFolders.contains(id) && !group.entries.isEmpty
        return DisclosureGroup(isExpanded: Binding(
            get: { isOpen },
            set: { open in
                setOpen(id, open)
                selection = .folder(id)
            })
        ) {
            if group.entries.isEmpty {
                Text("No transcripts")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .selectionDisabled()
            }
            ForEach(group.entries) { row($0, showsFolder: false, tag: .transcript($0.id)) }
        } label: {
            folderLabel(group.folder, icon: library.folder.flatMap {
                FolderIconStore(data: iconData).icon(for: group.folder.url, in: $0)
            })
                .tag(SidebarSelection.folder(id))
                // Simultaneous, so the List still selects the row on the same click. The
                // List applies that selection after the tap ends, so `selection` still
                // says whether the folder was selected before this click.
                .simultaneousGesture(TapGesture().onEnded {
                    if selection == .folder(id) { setOpen(id, !isOpen) }
                })
        }
    }

    private func setOpen(_ id: LibraryFolder.ID, _ open: Bool) {
        if open {
            collapsedFolders.remove(id)
            expandedFolders.insert(id)
        } else {
            expandedFolders.remove(id)
            collapsedFolders.insert(id)
        }
    }

    private func folderLabel(_ folder: LibraryFolder, icon: FolderIcon?) -> some View {
        Label { Text(folder.name) } icon: { FolderBadge(icon: icon) }
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            // The whole row, not just the icon and the name, is the drop target.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(Color.accentColor.opacity(dropTarget == folder.id ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
            // Organization folders are the only drop targets. The drop is the same
            // request as Move to, so its guards, collision rule and errors apply.
            .dropDestination(for: String.self) { ids, _ in
                // A drop ends the targeting whatever the outcome (isTargeted may not report
                // the end when the move raises a prompt right away).
                dropTarget = nil
                guard ids.count == 1,
                      let item = library.items.first(where: { $0.id == ids[0] }), item.isManaged else { return false }
                // Already there: nothing to change on disk.
                if item.group?.standardizedFileURL == folder.url.standardizedFileURL { return false }
                onRequest(.move(item, to: folder))
                return true
            } isTargeted: { targeted in
                if targeted { dropTarget = folder.id } else if dropTarget == folder.id { dropTarget = nil }
            }
            .contextMenu {
                Button("Rename Folder…") { onRequest(.renameFolder(folder)) }
                Button("Edit Icon…") { onRequest(.editFolderIcon(folder)) }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.url])
                }
                Divider()
                Button("Move to Trash…", role: .destructive) { onRequest(.trashFolder(folder)) }
            }
    }

    @ViewBuilder
    private func entryMenu(_ item: LibraryTranscript) -> some View {
        if item.isManaged {
            Button("Rename…") { onRequest(.rename(item)) }
            Button(item.isPinned ? "Unpin" : "Pin") { onRequest(.togglePin(item)) }
            Button(item.isArchived ? "Unarchive" : "Archive") { onRequest(.toggleArchive(item)) }
            Menu("Move to") {
                if item.group != nil {
                    Button("No Folder") { onRequest(.move(item, to: nil)) }
                }
                ForEach(library.folders.filter { $0.url.standardizedFileURL != item.group?.standardizedFileURL }) { folder in
                    Button(folder.name) { onRequest(.move(item, to: folder)) }
                }
                Divider()
                Button("New Folder…") { onRequest(.newFolder(moving: item)) }
            }
            Divider()
        }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([item.markdownURL])
        }
        if item.isManaged {
            Button("Move to Trash…", role: .destructive) { onRequest(.trash(item)) }
        }
        Divider()
        refreshMenu
    }

    // The same refresh as View › Refresh Transcripts (⌘R).
    private var refreshMenu: some View {
        Button("Refresh Transcripts", action: onRefresh)
    }

    // Quiet and specific: it says why the list is empty, and what fills it.
    private var emptyMessage: String {
        switch destination {
        case .none:
            "Choose an output folder to see saved transcripts here."
        case .unavailable:
            "The output folder is unavailable, so its transcripts can’t be listed."
        case .ready:
            if let error = library.loadError {
                "Couldn’t read the output folder: \(error)"
            } else if library.isLoading {
                "Looking for transcripts…"
            } else {
                "Transcripts saved in this folder appear here."
            }
        }
    }
}

// Transcribe as a calm navigation item (LTR-96): a faint accent pill while New
// Transcription is shown, a hover fill otherwise. The List still selects the row
// (click, arrow keys, VoiceOver); its full accent highlight is covered by the sidebar
// ground, drawn over the row's whole selection area.
private struct TranscribeRow: View {
    let isActive: Bool
    let isRecording: Bool
    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    // ponytail: the native selection area around the row's content, measured at the
    // default sidebar icon size (pill x 10–180 around content x 25–173, 8 pt above and
    // below). A larger system sidebar size may show the native highlight's edges.
    private static let pillInsets = EdgeInsets(top: -8, leading: -15, bottom: -8, trailing: -7)
    private static let coverInsets = EdgeInsets(top: -9, leading: -18, bottom: -9, trailing: -10)

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text("Transcribe")
                    .fontWeight(isActive ? .semibold : .regular)
            } icon: {
                Image(systemName: "waveform")
                    .foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 0)
            if isRecording {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
        }
        .font(.callout)
        // The row's own colour also on the selected row, which would turn it white.
        .foregroundStyle(Color(nsColor: .labelColor))
        .background {
            ZStack {
                Theme.sidebar.padding(Self.coverInsets)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill)
                    .overlay {
                        if isActive && contrast == .increased {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                        }
                    }
                    .padding(Self.pillInsets)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRecording ? "Recording" : "")
    }

    private var fill: Color {
        if isActive { return Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.15) }
        return isHovered ? Color.primary.opacity(0.06) : .clear
    }
}

private struct SidebarTranscriptRow: View {
    let item: LibraryTranscript
    // Pinned and archived entries are listed away from their folder, so they say where it is.
    let showsFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isNew { NewBadge() }
            }
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .help(item.createdAt.map { "Created \($0.formatted(date: .long, time: .shortened))" }
            ?? "Saved \(item.savedAt.formatted(date: .long, time: .shortened))")
        .accessibilityElement(children: .combine)
    }

    // Folder (when away from it), the creation date (else the save date), then the length.
    private var detail: String {
        var parts: [String] = []
        if showsFolder, let group = item.group { parts.append(group.lastPathComponent) }
        parts.append(item.sortDate.formatted(date: .abbreviated, time: .shortened))
        if let duration = item.header.duration { parts.append(TimestampFormat.string(duration)) }
        return parts.joined(separator: " · ")
    }
}

// "New": saved by a transcription and not opened yet. Small and quiet; on a selected
// row it turns white so it stays readable on the selection colour.
private struct NewBadge: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text("New")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(prominence == .increased ? Color.white : Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                (prominence == .increased ? Color.white : Color.accentColor).opacity(0.18),
                in: Capsule())
            .fixedSize()
    }
}

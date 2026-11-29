import Foundation

// Everything the app does to the files of the library, as plain Foundation so it
// is tested as it is. Nothing here rewrites a Markdown file or a timing sidecar:
// writing a new entry creates files, every other operation only renames or moves
// whole files and folders, or edits `entry.json`. Nothing deletes permanently.
nonisolated enum LibraryOperations {
    // MARK: writing a new entry

    struct WrittenEntry: Equatable, Sendable {
        var folder: URL
        var markdown: URL
        // Set when only `entry.json` could not be written; the transcript is saved.
        var metadataWarning: String?
    }

    // Creates `<parent>/<Name>/`, or `<Name> 2`, `<Name> 3`, … when the name is
    // taken. An existing file or folder is never reused or overwritten.
    static func createFolder(named baseName: String, in parent: URL) throws -> URL {
        let name = EntryName.sanitized(baseName)
        for attempt in 1...9999 {
            let url = parent.appendingPathComponent(attempt == 1 ? name : "\(name) \(attempt)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw LibraryError.tooManyCollisions
    }

    // Writes a finished transcript as an entry: `<Name>/<Name>.md` (the sidecar is
    // written beside it by the caller) plus `entry.json`. Into a new folder, or into the
    // folder of a recording (`existingFolder`), which already holds its audio.
    // If a step before the Markdown fails, a folder created here is removed again,
    // so no half-written entry is left behind. A failed `entry.json` is only a
    // warning: the transcript is saved and still listed.
    static func writeEntry(
        baseName: String,
        in parent: URL,
        existingFolder: URL? = nil,
        markdown: String,
        createdAt: Date,
        writeMetadata: (EntryMetadata, URL) throws -> Void = EntryMetadata.create
    ) throws -> WrittenEntry {
        let folder = try existingFolder ?? createFolder(named: baseName, in: parent)
        let markdownURL = folder.appendingPathComponent(folder.lastPathComponent + ".md")
        do {
            // Foundation traps if .withoutOverwriting is combined with .atomic.
            try Data(markdown.utf8).write(to: markdownURL, options: .withoutOverwriting)
        } catch {
            if existingFolder == nil { try? FileManager.default.removeItem(at: folder) }
            throw error
        }

        var warning: String?
        do {
            if EntryMetadata.read(in: folder) == .missing {
                try writeMetadata(EntryMetadata(createdAt: createdAt, unopened: true), folder)
            } else {
                // A recording's entry.json exists since Stop; the transcript makes it new.
                try EntryMetadata.update(in: folder) { $0.unopened = true }
            }
        } catch {
            warning = "Library details weren’t saved (\(EntryMetadata.fileName): \(error.localizedDescription)) "
                + "The transcript is saved; it is listed without a creation date until it is pinned or archived."
        }
        return WrittenEntry(folder: folder, markdown: markdownURL, metadataWarning: warning)
    }

    // A finished recording becomes an entry folder holding its audio and
    // `entry.json` (created before the file is moved in, so a failure leaves the
    // staged recording where it is). The transcript is added to the same folder
    // when the recording has been transcribed. Returns the audio file's new URL.
    // A `bookmarks.json` beside the staged audio (LTR-36) is copied in first, so the
    // entry never shows its audio without its bookmarks; the staged original stays
    // until the caller removes the staging folder after this returns, so a failed
    // save keeps audio and bookmarks together for the retry.
    static func saveRecording(_ staged: URL, baseName: String, in parent: URL, startedAt: Date) throws -> URL {
        let folder = try createFolder(named: baseName, in: parent)
        do {
            try EntryMetadata.create(EntryMetadata(createdAt: startedAt), folder)
            let stagedBookmarks = staged.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName)
            if FileManager.default.fileExists(atPath: stagedBookmarks.path) {
                try FileManager.default.copyItem(at: stagedBookmarks, to: folder.appendingPathComponent(BookmarksFile.fileName))
            }
            let audio = folder.appendingPathComponent(folder.lastPathComponent + "." + staged.pathExtension)
            try FileManager.default.moveItem(at: staged, to: audio)
            return audio
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // MARK: organization folders

    static func createOrganizationFolder(named raw: String, in root: URL) throws -> LibraryFolder {
        let name = try EntryName.validated(raw).get()
        let url = root.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw LibraryError.nameTaken(name)
        }
        return LibraryFolder.current(at: url)
    }

    // MARK: managing an organization folder

    // What is inside a folder: transcripts the app manages (entry folders that hold
    // only what the app writes) and anything else.
    struct FolderContents: Equatable, Sendable {
        var entryCount = 0
        // Items the app did not create: loose files, legacy transcripts, subfolders,
        // and anything extra inside an entry ("Entry/name").
        var unmanaged: [String] = []
        var isSafeToTrash: Bool { unmanaged.isEmpty }
    }

    // Fails closed: a folder that cannot be listed is an error, never "empty".
    static func inspect(_ folder: LibraryFolder) throws -> FolderContents {
        var found = FolderContents()
        for child in try contents(of: folder.url) {
            let name = child.lastPathComponent
            if name == ".DS_Store" { continue }
            if isDirectory(child), try isManagedEntry(child, unmanaged: &found.unmanaged) {
                found.entryCount += 1
            } else if !found.unmanaged.contains(name) {
                found.unmanaged.append(name)
            }
        }
        found.unmanaged.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return found
    }

    private static func contents(of url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    // An entry folder holding only the files the app writes into one: its Markdown
    // and sidecar, entry.json, bookmarks.json and audio, or a legacy YouTube
    // package's source.json (written up to v0.9, doc-3 Addendum 14). Foreign files inside are
    // reported as "Entry/name" in `unmanaged` (and the entry still counts, so the
    // folder is not trashed).
    private static func isManagedEntry(_ folder: URL, unmanaged: inout [String]) throws -> Bool {
        let isEntry: Bool
        switch LibraryScanner.entryFolder(at: folder, group: nil) {
        case .entry: isEntry = true
        case .incomplete: isEntry = EntryMetadata.read(in: folder).metadata != nil
        case .notAnEntry: isEntry = false
        }
        guard isEntry else { return false }
        for child in try contents(of: folder) {
            let name = child.lastPathComponent
            let lower = name.lowercased()
            let known = name == ".DS_Store" || name == EntryMetadata.fileName || name == SourcePackageFile.manifestName
                || name == BookmarksFile.fileName
                || lower.hasSuffix(".md") || lower.hasSuffix("." + TranscriptSidecar.fileExtension)
                || AudioResolution.supportedExtensions.contains((name as NSString).pathExtension.lowercased())
            if !known || isDirectory(child) { unmanaged.append(folder.lastPathComponent + "/" + name) }
        }
        return true
    }

    // Renames the folder; its contents are untouched. Refused (nothing changes)
    // for an invalid name, a name that is taken, or a folder that is no longer the
    // one that was listed.
    static func renameFolder(_ folder: LibraryFolder, to raw: String) throws -> LibraryFolder {
        let name = try EntryName.validated(raw).get()
        guard isDirectory(folder.url), folder.isUnchanged else { throw LibraryError.missing(folder.name) }
        let target = folder.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        if folder.name == name { return folder }
        if exists(target), !isSame(target, folder.url) { throw LibraryError.nameTaken(name) }
        try rename(folder.url, to: target)
        return LibraryFolder(url: target, fileNumber: folder.fileNumber)
    }

    // Moves the folder and everything in it to the Trash, only when it is the
    // folder that was listed and holds nothing but managed transcripts. A failure
    // deletes nothing.
    static func trashFolder(
        _ folder: LibraryFolder,
        using trasher: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        guard isDirectory(folder.url), folder.isUnchanged else { throw LibraryError.missing(folder.name) }
        guard try inspect(folder).isSafeToTrash else { throw LibraryError.folderHasOtherFiles(folder.name) }
        try trasher(folder.url)
    }

    // MARK: a recording without a transcript (LTR-91)

    // Remove: the recording is no longer offered for transcription. Only its
    // entry.json changes; the audio stays where it is.
    static func dismissRecording(at folder: URL) throws {
        guard isDirectory(folder) else { throw LibraryError.missing(folder.lastPathComponent) }
        try EntryMetadata.update(in: folder) { $0.dismissed = true }
    }

    // Moves a recording entry the app created to the Trash: a folder with a valid
    // entry.json, no transcript, and nothing but entry.json, bookmarks.json and audio.
    // Anything else in it refuses the move, and a failure deletes nothing.
    static func trashRecording(
        at folder: URL,
        using trasher: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        let name = folder.lastPathComponent
        guard isDirectory(folder) else { throw LibraryError.missing(name) }
        guard case .incomplete = LibraryScanner.entryFolder(at: folder, group: nil),
              EntryMetadata.read(in: folder).metadata != nil else { throw LibraryError.notARecording(name) }
        for child in try contents(of: folder) {
            let file = child.lastPathComponent
            let known = file == ".DS_Store" || file == EntryMetadata.fileName || file == BookmarksFile.fileName
                || AudioResolution.supportedExtensions.contains((file as NSString).pathExtension.lowercased())
            if !known || isDirectory(child) { throw LibraryError.folderHasOtherFiles(name) }
        }
        try trasher(folder)
    }

    // MARK: managing an entry

    static func setPinned(_ item: LibraryTranscript, _ pinned: Bool) throws -> LibraryTranscript {
        try updateMetadata(item) { $0.pinned = pinned }
    }

    static func setArchived(_ item: LibraryTranscript, _ archived: Bool) throws -> LibraryTranscript {
        try updateMetadata(item) { $0.archived = archived }
    }

    private static func updateMetadata(_ item: LibraryTranscript, _ change: (inout EntryMetadata) -> Void) throws -> LibraryTranscript {
        try requireManaged(item)
        try EntryMetadata.update(in: item.entryFolderURL, change)
        var updated = item
        updated.metadata = EntryMetadata.read(in: item.entryFolderURL)
        return updated
    }

    // The transcript was opened: it is no longer new. Nothing is written for one that is not.
    static func markOpened(_ item: LibraryTranscript) throws -> LibraryTranscript {
        guard item.isNew else { return item }
        return try updateMetadata(item) { $0.unopened = false }
    }

    // Renames the entry folder, its Markdown file and its timing sidecar to the
    // same name. Contents are untouched, so the Markdown and sidecar keep their
    // bytes and `entry.json` keeps the creation time. A name that is invalid or
    // taken is refused before anything changes; a step that fails is rolled back.
    static func rename(_ item: LibraryTranscript, to raw: String) throws -> LibraryTranscript {
        try requireManaged(item)
        let name = try EntryName.validated(raw).get()
        let folder = item.entryFolderURL
        let parent = folder.deletingLastPathComponent()
        let newFolder = parent.appendingPathComponent(name, isDirectory: true)
        let newMarkdown = newFolder.appendingPathComponent(name + ".md")
        let sidecar = item.sidecarURL
        let hasSidecar = FileManager.default.fileExists(atPath: sidecar.path)

        guard FileManager.default.fileExists(atPath: item.markdownURL.path) else {
            throw LibraryError.missing(item.title)
        }
        if folder.lastPathComponent == name, item.markdownURL.lastPathComponent == name + ".md" { return item }

        // Names are checked against what is on disk now, before anything moves.
        if exists(newFolder), !isSame(newFolder, folder) { throw LibraryError.nameTaken(name) }
        let markdownTarget = folder.appendingPathComponent(name + ".md")
        if exists(markdownTarget), !isSame(markdownTarget, item.markdownURL) { throw LibraryError.nameTaken(name + ".md") }
        let sidecarTarget = SidecarFile.url(besides: markdownTarget)
        if hasSidecar, exists(sidecarTarget), !isSame(sidecarTarget, sidecar) {
            throw LibraryError.nameTaken(sidecarTarget.lastPathComponent)
        }

        var steps: [(from: URL, to: URL)] = []
        if item.markdownURL.lastPathComponent != name + ".md" { steps.append((item.markdownURL, markdownTarget)) }
        if hasSidecar, sidecar.lastPathComponent != sidecarTarget.lastPathComponent { steps.append((sidecar, sidecarTarget)) }
        if folder.lastPathComponent != name { steps.append((folder, newFolder)) }
        try perform(steps)

        var renamed = item
        renamed.markdownURL = newMarkdown
        return renamed
    }

    // Moves the whole entry folder into the top level (`root`) or into an
    // organization folder directly below it. Nothing inside it changes.
    static func move(_ item: LibraryTranscript, to destination: URL, root: URL) throws -> LibraryTranscript {
        try requireManaged(item)
        let isRoot = isSame(destination, root)
        let isFolder = isSame(destination.deletingLastPathComponent(), root)
        guard isRoot || isFolder, isDirectory(destination) else { throw LibraryError.outsideLibrary }

        let folder = item.entryFolderURL
        guard exists(folder) else { throw LibraryError.missing(item.title) }
        if isSame(folder.deletingLastPathComponent(), destination) { return item }

        let target = destination.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        if exists(target) { throw LibraryError.nameTaken(folder.lastPathComponent) }
        try FileManager.default.moveItem(at: folder, to: target)

        var moved = item
        moved.markdownURL = target.appendingPathComponent(item.markdownURL.lastPathComponent)
        moved.group = isRoot ? nil : destination
        return moved
    }

    // MARK: delete

    // What the confirmation names: every file in the entry folder, with its size.
    static func contents(of item: LibraryTranscript) -> [(name: String, bytes: Int64)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: item.entryFolderURL, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url.lastPathComponent, Int64(values.fileSize ?? 0))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // Moves the whole entry folder to the Trash. If that fails the entry stays
    // where it is: there is no permanent-deletion fallback.
    static func trash(
        _ item: LibraryTranscript,
        using trasher: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        try requireManaged(item)
        guard exists(item.entryFolderURL) else { throw LibraryError.missing(item.title) }
        try trasher(item.entryFolderURL)
    }

    // MARK: helpers

    // The item is a snapshot: refuse when the files on disk are no longer the ones
    // it describes (moved or replaced in Finder since), rather than act on whatever
    // now sits at the path.
    private static func requireManaged(_ item: LibraryTranscript) throws {
        guard item.isManaged else { throw LibraryError.notManaged }
        guard exists(item.markdownURL), isDirectory(item.entryFolderURL) else { throw LibraryError.missing(item.title) }
    }

    private static func exists(_ url: URL) -> Bool {
        (try? url.checkResourceIsReachable()) == true || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    // Asks the file system each time: a URL caches the resource values it has read.
    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType,
              type == .typeDirectory,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return isDirectory.boolValue
    }

    // The same file or folder, also when only the case of the name differs on a
    // case-insensitive volume.
    private static func isSame(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let x = try? a.resourceValues(forKeys: key).fileResourceIdentifier as? NSObject,
              let y = try? b.resourceValues(forKeys: key).fileResourceIdentifier as? NSObject else {
            return a.standardizedFileURL.path == b.standardizedFileURL.path
        }
        return x.isEqual(y)
    }

    // Moves each file in turn; if one fails, the ones already moved go back.
    private static func perform(_ steps: [(from: URL, to: URL)]) throws {
        var done: [(from: URL, to: URL)] = []
        do {
            for step in steps {
                try rename(step.from, to: step.to)
                done.append(step)
            }
        } catch {
            for step in done.reversed() { try? rename(step.to, to: step.from) }
            throw error
        }
    }

    // A case-only change is two moves, because the target "exists" as the source.
    private static func rename(_ from: URL, to: URL) throws {
        if exists(to), isSame(from, to) {
            let temporary = from.deletingLastPathComponent()
                .appendingPathComponent(".LocalTranscriber-\(UUID().uuidString).tmp")
            try FileManager.default.moveItem(at: from, to: temporary)
            do {
                try FileManager.default.moveItem(at: temporary, to: to)
            } catch {
                try? FileManager.default.moveItem(at: temporary, to: from)
                throw error
            }
        } else {
            try FileManager.default.moveItem(at: from, to: to)
        }
    }
}

// The manifest of a legacy YouTube source package (v0.6-v0.9). No longer
// written; still an app-owned file in an entry folder (doc-3 Addendum 14).
nonisolated enum SourcePackageFile {
    static let manifestName = "source.json"
}

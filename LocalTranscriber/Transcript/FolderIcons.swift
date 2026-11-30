import Foundation

// A folder's chosen look in the sidebar (LTR-94): an SF Symbol from a curated set
// or one emoji, on a tint from a small palette. App metadata only: it lives in the
// app's preferences, never in the output folder, keyed by the folder's path
// relative to that output folder. A folder renamed or removed outside the app
// loses its icon (its key no longer matches) and the stale entry is pruned.
nonisolated struct FolderIcon: Codable, Equatable, Sendable {
    enum Glyph: Codable, Equatable, Sendable {
        case symbol(String)
        case emoji(String)
    }

    var glyph: Glyph
    var tint: FolderTint
}

// Muted, editorial tints; the colors themselves are in the app (Theme).
nonisolated enum FolderTint: String, Codable, CaseIterable, Sendable {
    case graphite, wine, clay, ochre, olive, sage, teal, slate, plum

    var title: String { rawValue.capitalized }
}

nonisolated enum FolderIconChoices {
    // Relevant to recordings, meetings, study and work; all exist in SF Symbols 5+.
    static let symbols = [
        "folder.fill", "tray.full.fill", "archivebox.fill", "doc.text.fill", "text.bubble.fill",
        "quote.bubble.fill", "bubble.left.and.bubble.right.fill", "mic.fill", "waveform", "headphones",
        "music.note", "phone.fill", "video.fill", "person.fill", "person.2.fill",
        "person.3.fill", "briefcase.fill", "building.2.fill", "graduationcap.fill", "book.fill",
        "books.vertical.fill", "lightbulb.fill", "star.fill", "heart.fill", "flag.fill",
        "bookmark.fill", "tag.fill", "calendar", "clock.fill", "globe.europe.africa.fill",
        "airplane", "house.fill", "leaf.fill", "sparkles", "hammer.fill",
        "chart.bar.fill", "stethoscope", "camera.fill",
    ]

    // The inline Emoji grid (LTR-97), same themes as the symbols; any other emoji
    // goes through the sheet's Other field.
    static let emojis = [
        "📁", "🗂️", "📚", "📖", "📝", "🗒️", "💬", "🗣️", "🎙️", "🎧",
        "🎵", "📞", "🎥", "👤", "👥", "💼", "🏢", "🎓", "🏫", "💡",
        "⭐️", "❤️", "🚩", "🔖", "🏷️", "📅", "⏰", "🌍", "✈️", "🏠",
        "🌿", "✨", "🔨", "📊", "🩺", "📷", "🧠", "🎯", "🔬", "☕️",
    ]

    // The first character of `text` when it is an emoji, else nil. Plain letters,
    // digits and symbols that only have a text presentation are refused.
    static func emoji(from text: String) -> String? {
        guard let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        let scalars = first.unicodeScalars
        let isEmoji = scalars.contains { $0.properties.isEmojiPresentation }
            || (scalars.count > 1 && scalars.first?.properties.isEmoji == true)
        return isEmoji ? String(first) : nil
    }
}

// All folder icons, per output folder (by its path), then per relative folder path.
nonisolated struct FolderIconStore: Codable, Equatable, Sendable {
    static let defaultsKey = "folderIcons"

    private(set) var byLibrary: [String: [String: FolderIcon]] = [:]

    init() {}

    // Unknown or damaged data reads as no icons; it is replaced on the next change.
    init(data: Data?) {
        self = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    // "Work" for <root>/Work; nil for anything not inside `root`.
    static func key(for folder: URL, in root: URL) -> String? {
        let base = root.libraryKey + "/", path = folder.libraryKey
        guard path.hasPrefix(base), path.count > base.count else { return nil }
        return String(path.dropFirst(base.count))
    }

    func icon(for folder: URL, in root: URL) -> FolderIcon? {
        Self.key(for: folder, in: root).flatMap { byLibrary[root.libraryKey]?[$0] }
    }

    // nil clears the folder's icon.
    mutating func set(_ icon: FolderIcon?, for folder: URL, in root: URL) {
        guard let key = Self.key(for: folder, in: root) else { return }
        var icons = byLibrary[root.libraryKey] ?? [:]
        icons[key] = icon
        byLibrary[root.libraryKey] = icons.isEmpty ? nil : icons
    }

    mutating func rename(_ folder: URL, to renamed: URL, in root: URL) {
        let icon = self.icon(for: folder, in: root)
        set(nil, for: folder, in: root)
        if let icon { set(icon, for: renamed, in: root) }
    }

    // Keeps only the icons of folders that exist now in this output folder.
    mutating func prune(keeping folders: [URL], in root: URL) {
        guard let icons = byLibrary[root.libraryKey] else { return }
        let existing = Set(folders.compactMap { Self.key(for: $0, in: root) })
        let kept = icons.filter { existing.contains($0.key) }
        byLibrary[root.libraryKey] = kept.isEmpty ? nil : kept
    }
}

import AppKit
import SwiftUI

// What the folder sheet is for (LTR-94): a new folder (optionally moving a
// transcript into it) or the icon of an existing one.
enum FolderSheetRequest: Identifiable {
    case new(moving: LibraryTranscript?)
    case edit(LibraryFolder)

    var id: String {
        switch self {
        case .new(let moving): "new:" + (moving?.id ?? "")
        case .edit(let folder): "edit:" + folder.id
        }
    }
}

// A folder's icon in the sidebar: the plain folder symbol, or the chosen symbol or
// emoji on a small tinted rounded square (Reminders-style, LTR-94).
struct FolderBadge: View {
    let icon: FolderIcon?
    var size: CGFloat = 18

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let icon {
            let tint = Theme.folderTint(icon.tint)
            let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            ZStack {
                switch icon.glyph {
                case .symbol(let name):
                    shape.fill(tint.gradient)
                    Image(systemName: name)
                        .font(.system(size: size * 0.54, weight: .semibold))
                        .foregroundStyle(.white)
                case .emoji(let emoji):
                    shape.fill(tint.opacity(0.24))
                    Text(emoji).font(.system(size: size * 0.66))
                }
            }
            .overlay(shape.strokeBorder(contrast == .increased ? AnyShapeStyle(.primary.opacity(0.6)) : AnyShapeStyle(.white.opacity(0.16)),
                                        lineWidth: contrast == .increased ? 1 : 0.5))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        } else {
            Image(systemName: "folder")
        }
    }
}

struct FolderIconSheet: View {
    let request: FolderSheetRequest
    let onDone: (_ name: String, _ icon: FolderIcon?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: Kind
    @State private var symbol: String
    @State private var emojiText: String
    @State private var tint: FolderTint
    @FocusState private var emojiFocused: Bool

    private enum Kind: String, CaseIterable { case none = "None", symbol = "Symbol", emoji = "Emoji" }

    init(request: FolderSheetRequest, initial: FolderIcon?, onDone: @escaping (String, FolderIcon?) -> Void) {
        self.request = request
        self.onDone = onDone
        var kind = Kind.none, symbol = FolderIconChoices.symbols[0], emoji = ""
        switch initial?.glyph {
        case .symbol(let name)?: kind = .symbol; symbol = name
        case .emoji(let value)?: kind = .emoji; emoji = value
        case nil: break
        }
        _kind = State(initialValue: kind)
        _symbol = State(initialValue: symbol)
        _emojiText = State(initialValue: emoji)
        _tint = State(initialValue: initial?.tint ?? .slate)
    }

    private var isNew: Bool { if case .new = request { true } else { false } }

    private var title: String {
        switch request {
        case .new(let moving): moving == nil ? "New Folder" : "New Folder and Move"
        case .edit(let folder): "Icon for “\(folder.name)”"
        }
    }

    // nil for None; also nil (and Done disabled) while the emoji field holds no emoji.
    private var icon: FolderIcon? {
        switch kind {
        case .none: nil
        case .symbol: FolderIcon(glyph: .symbol(symbol), tint: tint)
        case .emoji: FolderIconChoices.emoji(from: emojiText).map { FolderIcon(glyph: .emoji($0), tint: tint) }
        }
    }

    private var canFinish: Bool {
        (!isNew || !name.trimmingCharacters(in: .whitespaces).isEmpty) && (kind != .emoji || icon != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            if isNew {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 12) {
                FolderBadge(icon: icon, size: 34)
                    .font(.system(size: 26))   // the plain folder symbol's size
                    .frame(width: 40, height: 40)
                Picker("Icon", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch kind {
            case .none:
                Text("The folder keeps the standard folder icon.")
                    .font(.caption).foregroundStyle(.secondary)
            case .symbol:
                symbolGrid
            case .emoji:
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        TextField("Emoji", text: $emojiText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                            .focused($emojiFocused)
                        Button(action: showEmojiPicker) {
                            Image(systemName: "face.smiling")
                        }
                        .help("Show Emoji & Symbols (Control-Command-Space)")
                        .accessibilityLabel("Show Emoji Picker")
                    }
                    Text("Choose one emoji in the Emoji & Symbols window, or type or paste it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if kind != .none { tintRow }
            Text("Saved by LocalScript, not in the folder. Renaming the folder in Finder resets its icon.")
                .font(.caption).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
                    onDone(name, icon)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canFinish)
            }
        }
        .padding(20)
        .frame(width: 440)
        // Choosing Emoji opens the system picker (LTR-97); the sheet opening on an
        // emoji icon does not, because onChange skips the initial value.
        .onChange(of: kind) { _, new in
            if new == .emoji { showEmojiPicker() }
        }
    }

    // The Character Viewer types into the first responder, so the field takes focus
    // first: on the next turn, when a field just shown by choosing Emoji exists.
    private func showEmojiPicker() {
        Task { @MainActor in
            emojiFocused = true
            // ponytail: a fixed wait for the focus to land; a focus callback if it ever misses.
            try? await Task.sleep(for: .milliseconds(100))
            // The call toggles the viewer, so an open one is left open.
            if !Self.characterViewerIsOpen { NSApp.orderFrontCharacterPalette(nil) }
        }
    }

    private static var characterViewerIsOpen: Bool {
        let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.CharacterPaletteIM").map(\.processIdentifier))
        guard !owners.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return windows.contains { ($0[kCGWindowOwnerPID as String] as? pid_t).map(owners.contains) ?? false }
    }

    private var symbolGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 10), spacing: 6) {
            ForEach(FolderIconChoices.symbols, id: \.self) { name in
                Button { symbol = name } label: {
                    Image(systemName: name)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 30, height: 30)
                        .background(symbol == name ? Theme.folderTint(tint).opacity(0.22) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(symbol == name ? Theme.folderTint(tint) : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(name)
                .accessibilityLabel(name.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                .accessibilityAddTraits(symbol == name ? .isSelected : [])
            }
        }
    }

    private var tintRow: some View {
        HStack(spacing: 8) {
            ForEach(FolderTint.allCases, id: \.self) { option in
                Button { tint = option } label: {
                    Circle()
                        .fill(Theme.folderTint(option))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(.primary.opacity(tint == option ? 0.8 : 0), lineWidth: 2).padding(-3))
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(option.title)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(tint == option ? .isSelected : [])
            }
        }
    }
}

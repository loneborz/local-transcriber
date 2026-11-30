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
    @State private var emojiText: String    // the chosen emoji ("" while none)
    @State private var otherText: String    // the Other field; "" after a grid pick
    @State private var tint: FolderTint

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
        _otherText = State(initialValue: FolderIconChoices.emojis.contains(emoji) ? "" : emoji)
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
                emojiGrid
                otherField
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

    // Inline like the symbols (LTR-97); a pick clears the Other field.
    private var emojiGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 10), spacing: 6) {
            ForEach(FolderIconChoices.emojis, id: \.self) { emoji in
                Button {
                    otherText = ""
                    emojiText = emoji
                } label: {
                    Text(emoji)
                        .font(.system(size: 17))
                        .frame(width: 30, height: 30)
                        .background(emojiText == emoji ? Theme.folderTint(tint).opacity(0.22) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(emojiText == emoji ? Theme.folderTint(tint) : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(emojiText == emoji ? .isSelected : [])
            }
        }
    }

    // Any emoji outside the grid: typed, pasted or from the system emoji input. Only
    // one emoji is kept, the one just added, so the field always matches the badge.
    private var otherField: some View {
        let binding = Binding<String>(
            get: { otherText },
            set: { new in
                let added = new.hasPrefix(otherText) ? String(new.dropFirst(otherText.count)) : new
                let emoji = FolderIconChoices.emoji(from: added) ?? FolderIconChoices.emoji(from: new)
                otherText = emoji ?? new
                emojiText = emoji ?? ""
            })
        return HStack(spacing: 8) {
            Text("Other").foregroundStyle(.secondary)
            TextField("Other", text: binding, prompt: Text("Type or paste an emoji"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: 180)
                .help("Type or paste one emoji, or press Control-Command-Space for Emoji & Symbols.")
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

import SwiftUI
import AppKit

// The v0.5 identity colors (doc-2, section 3). Values come from the Wavesweb and
// Local Transcriber website design systems; nothing else is introduced. Each
// color has light, dark and Increase Contrast variants.
enum Theme {
    // Window ground, continued under the title bar.
    static let paper = color(light: 0xF3F0EA, dark: 0x171214)
    // The sidebar: the same warm ground as the window, one step lighter in Dark
    // and one step darker in Light, so both appearances keep the same relation
    // between sidebar and content instead of the system's cool, wallpaper-tinted material.
    static let sidebar = color(light: 0xEAE5DC, dark: 0x1F1819)
    // The import zone.
    static let recessed = color(light: 0xE8E2D9, dark: 0x171214)
    // The composer's record toolbar and the Review surfaces.
    static let raised = color(light: 0xFAF8F4, dark: 0x251E20)
    // Surface borders and dividers.
    static let rule = color(light: 0xD4C9BD, dark: 0x3A3133, highContrastLight: 0xA89D96, highContrastDark: 0x605855)
    // The one italic brand word and the underline of output links.
    static let emphasis = color(light: 0x762F3D, dark: 0xD7A3AD)
    // The live waveform's app-audio line beside the wine microphone line (LTR-98): a warm taupe ink.
    static let secondaryWave = color(light: 0x7C706A, dark: 0xA99E97)

    // Folder badge tints (LTR-94): muted, and dark enough in both appearances for a white symbol.
    static func folderTint(_ tint: FolderTint) -> Color {
        switch tint {
        case .graphite: color(light: 0x5E5A57, dark: 0x77716C)
        case .wine: color(light: 0x762F3D, dark: 0x9A4757)
        case .clay: color(light: 0x9C5338, dark: 0xA9603F)
        case .ochre: color(light: 0x95711F, dark: 0x9C7A2C)
        case .olive: color(light: 0x666C2E, dark: 0x787F3B)
        case .sage: color(light: 0x4F7259, dark: 0x5C8468)
        case .teal: color(light: 0x2C6D71, dark: 0x377F83)
        case .slate: color(light: 0x475D80, dark: 0x5770A0)
        case .plum: color(light: 0x6A4675, dark: 0x7F578B)
        }
    }

    private static func color(light: UInt32, dark: UInt32, highContrastLight: UInt32? = nil, highContrastDark: UInt32? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: rgb(dark)
            case .accessibilityHighContrastAqua?: rgb(highContrastLight ?? light)
            case .accessibilityHighContrastDarkAqua?: rgb(highContrastDark ?? dark)
            default: rgb(light)
            }
        })
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension View {
    // A bordered surface: radius 16, a 1 px rule, no shadow.
    func surface() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Theme.rule, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

// The one appearance preference (LTR-63). It is set on the application, so every
// open and future window, Settings included, follows it; System (nil) follows macOS live.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"
    var id: Self { self }

    var title: String { rawValue.capitalized }

    // Reads the stored choice; a missing or unknown value is System.
    static func apply() {
        let stored = AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
        NSApplication.shared.appearance = switch stored {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

import AppKit
import CoreText
import SwiftUI

/// The Android app's identity, translated to the Mac (see docs/design-notes.md).
/// Colours are defined in code (no asset catalog without Xcode), each with a light and dark value.
enum Theme {
    // MARK: Colours

    /// Tint, prominent buttons, selection. Dark value darkened from Android's #D68A7E so white
    /// text on it stays above 4.5:1 (design-notes §2).
    static let accent = dynamic(light: 0x7A2E2A, dark: 0xB5554A)
    /// Accent-coloured text and links.
    static let accentText = dynamic(light: 0x7A2E2A, dark: 0xD68A7E)
    static let paper = dynamic(light: 0xF4EFE6, dark: 0x1F1B18)
    static let paperRaised = dynamic(light: 0xFBF8F2, dark: 0x2A2521)
    static let ink = dynamic(light: 0x2A2420, dark: 0xEDE6DA)
    static let inkSoft = dynamic(light: 0x5E554D, dark: 0xB3A99C)
    static let rule = dynamic(light: 0xD8CFC0, dark: 0x3A332D)
    static let brass = Color(hex: 0xB08D57)
    static let brassInk = Color(hex: 0x2A2420)

    // MARK: Type

    /// Fraunces, as on Android: optical size 72 for display sizes, 14 for small headings; SOFT 50, WONK 0.
    static func serif(_ size: CGFloat, weight: CGFloat = 400) -> Font {
        let opticalSize: CGFloat = size >= 24 ? 72 : 14
        guard let base = NSFont(name: "Fraunces-Regular", size: size) else {
            return .system(size: size, weight: weight >= 600 ? .semibold : .regular, design: .serif)
        }
        let variations: [NSNumber: CGFloat] = [
            fourCC("wght"): weight,
            fourCC("opsz"): opticalSize,
            fourCC("SOFT"): 50,
            fourCC("WONK"): 0,
        ]
        let descriptor = base.fontDescriptor.addingAttributes([
            NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): variations,
        ])
        let font = NSFont(descriptor: descriptor, size: size) ?? base
        return Font(font as CTFont)
    }

    /// IBM Plex Mono: catalogue lines, timecodes, dBFS readouts.
    static func mono(_ size: CGFloat = 12, medium: Bool = false) -> Font {
        let name = medium ? "IBMPlexMono-Medium" : "IBMPlexMono-Regular"
        return NSFont(name: name, size: size) != nil
            ? .custom(name, fixedSize: size)
            : .system(size: size, design: .monospaced)
    }

    /// Registers the bundled fonts for this process. Missing fonts fall back to system fonts.
    static func registerFonts() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return }
        for file in files where file.pathExtension == "ttf" || file.pathExtension == "otf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    // MARK: Helpers

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }

    private static func fourCC(_ s: String) -> NSNumber {
        NSNumber(value: s.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

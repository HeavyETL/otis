import SwiftUI

enum OtisTheme {
    static let spacingSmall: CGFloat = 8
    static let spacingMedium: CGFloat = 16
    static let spacingLarge: CGFloat = 28
    static let cornerRadius: CGFloat = 12

    // Brand pink from webpage/styles/minimal.css (--color-accent and
    // --color-accent-soft). Used for highlights only; AppKit controls keep
    // the system accent so they match the rest of the OS.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0xF0 / 255, green: 0x7C / 255,
                      blue: 0xAC / 255, alpha: 1)
            : NSColor(srgbRed: 0xA8 / 255, green: 0x32 / 255,
                      blue: 0x68 / 255, alpha: 1)
    })
    static let accentSoft = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0x32 / 255, green: 0x1D / 255,
                      blue: 0x26 / 255, alpha: 1)
            : NSColor(srgbRed: 0xFF / 255, green: 0xF1 / 255,
                      blue: 0xF6 / 255, alpha: 1)
    })
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}


import AppKit
import SwiftUI

/// Ufolio's colours. The alien's green is for the brand (the alien, the website's headlines) and for what's on or safe.
/// Controls are Apple's neutral: graphite fills, white words and outlines (Project Beautify, 19 December 2026; they were
/// green). Settings › Appearance can follow the Mac's accent colour instead.
@MainActor
enum Brand {
    /// The little green man's green (UfolioLogo's Alien).
    static let alienGreen = NSColor(srgbRed: 0.42, green: 0.86, blue: 0.36, alpha: 1)

    /// A filled control (a prominent button, a slider, a ticked box): white on it is about 5:1, in Light and Dark.
    static let graphite = NSColor(srgbRed: 0.424, green: 0.424, blue: 0.439, alpha: 1)

    static var accent: NSColor { Prefs.bool(Prefs.useMacAccent) ? .controlAccentColor : graphite }
    /// A control that's only words, and the outline round what's chosen: the text colour, so they're crisp on glass.
    static var ink: Color { Prefs.bool(Prefs.useMacAccent) ? .accentColor : .primary }
    /// A small mark that stands out among grey ones (a tab's Split View mark, a speaker that's playing).
    static var mark: NSColor { Prefs.bool(Prefs.useMacAccent) ? .controlAccentColor : .labelColor }
    /// Text on an accent-filled button: whichever of white and near-black reads.
    static var onAccent: NSColor {
        guard let c = accent.usingColorSpace(.sRGB) else { return .white }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        return luminance > 0.4 ? NSColor(white: 0.08, alpha: 1) : .white
    }
}

/// The accent and Ufolio's button for a SwiftUI surface, following the setting as it changes.
private struct BrandTint: ViewModifier {
    @AppStorage(Prefs.useMacAccent) private var useMac = false
    func body(content: Content) -> some View {
        content.tint(useMac ? Color.accentColor : Color(nsColor: Brand.graphite)).buttonStyle(UfolioButtonStyle())
    }
}

extension View {
    func brandTint() -> some View { modifier(BrandTint()) }
}

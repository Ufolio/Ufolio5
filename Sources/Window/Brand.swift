import AppKit
import SwiftUI

/// Ufolio's own colour: the alien's green, for buttons, switches, selections and focus rings
/// (Settings › Appearance can follow the Mac's accent colour instead).
@MainActor
enum Brand {
    /// The little green man's green (UfolioLogo's Alien).
    static let alienGreen = NSColor(srgbRed: 0.42, green: 0.86, blue: 0.36, alpha: 1)

    static var accent: NSColor { Prefs.bool(Prefs.useMacAccent) ? .controlAccentColor : alienGreen }
    /// The address capsule's focus ring: the accent at the strength macOS draws its own.
    static var focusRing: NSColor { Prefs.bool(Prefs.useMacAccent) ? .keyboardFocusIndicatorColor : alienGreen.withAlphaComponent(0.6) }
}

/// The accent for a SwiftUI surface, following the setting as it changes.
private struct BrandTint: ViewModifier {
    @AppStorage(Prefs.useMacAccent) private var useMac = false
    func body(content: Content) -> some View {
        content.tint(useMac ? Color.accentColor : Color(nsColor: Brand.alienGreen))
    }
}

extension View {
    func brandTint() -> some View { modifier(BrandTint()) }
}

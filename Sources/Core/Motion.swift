import AppKit
import SwiftUI

/// Ufolio is still: nothing in the app animates (the owner's call), apart from the setup guide and the
/// Bookmarks and History card sliding out (LibraryCard), which move unless the Mac's Reduce Motion or
/// Ufolio's own (Settings › Accessibility) is on. Everything
/// that animates asks `reduced` (always true) or uses `smooth`/`hover`/`spring` (always nil); the
/// guide asks `guideStill` and uses the `guide…` curves. The AppKit side is in Design.swift.
enum Motion {
    /// Whether to keep things still: always, outside the setup guide.
    static var reduced: Bool { true }
    /// The setup guide's own: the Mac's Reduce Motion, or Ufolio's own (Settings › Accessibility).
    static var guideStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    /// SwiftUI: a state change easing into place. Nil: Ufolio is still.
    static var smooth: Animation? { nil }
    /// SwiftUI: hover and press feedback. Nil: Ufolio is still.
    static var hover: Animation? { nil }
    /// SwiftUI: something arriving. Nil: Ufolio is still.
    static var spring: Animation? { nil }

    /// The setup guide's curves (nil with Reduce Motion).
    static var guideHover: Animation? { guideStill ? nil : .snappy(duration: 0.16) }
    static var guideSpring: Animation? { guideStill ? nil : .spring(response: 0.3, dampingFraction: 0.8) }
}

/// A button that dips a little as it's pressed and springs back, so a click feels physical
/// (it only dims with Reduce Motion). For Ufolio's own tiles, cards and icon buttons; full-width
/// rows keep `.plain`, as a whole row shrinking reads as a glitch rather than a press.
struct PopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PopButtonStyle {
    static var pop: PopButtonStyle { PopButtonStyle() }
}

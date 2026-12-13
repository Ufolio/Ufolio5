import AppKit
import SwiftUI

/// Motion every part of Ufolio shares: short, on Apple's curves, and still when Reduce Motion is
/// on (the Mac's, or Ufolio's own in Settings › Accessibility). The AppKit side is in Design.swift.
enum Motion {
    /// Whether to keep things still: the Mac's Reduce Motion, or Ufolio's own (Settings › Accessibility).
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    /// SwiftUI: a state change easing into place (a switch, a status, a list changing).
    static var smooth: Animation? { reduced ? nil : .smooth(duration: 0.26) }
    /// SwiftUI: hover and press feedback.
    static var hover: Animation? { reduced ? nil : .snappy(duration: 0.16) }
    /// SwiftUI: something arriving, or lifting under the pointer.
    static var spring: Animation? { reduced ? nil : .spring(response: 0.3, dampingFraction: 0.8) }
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

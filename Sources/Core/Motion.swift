import AppKit
import SwiftUI

/// Ufolio's toolbar, tabs and sidebar are still (the owner's call). The setup guide, the Bookmarks and History card
/// sliding out (LibraryCard) and content's light touches (`content…` below) move unless the Mac's Reduce Motion or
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

    /// Content's own light motion (the start page, Settings, Bookmarks and History; Project Beautify, the owner's call on
    /// 19 December 2026): hover, press and things arriving, never anything that runs by itself. The toolbar, tabs and
    /// sidebar stay still (they ask `reduced`). Nil with Reduce Motion, the Mac's or Ufolio's own.
    ///
    /// Six icons move on their own spot when you use them, the toolbar's and tabs' too (the owner's call, 19 December 2026):
    /// the bookmark star, Reload, a tab's mute button, Downloads, Copy and The Vault's padlock. Nothing round them moves.
    static var contentStill: Bool { guideStill }
    static var contentHover: Animation? { contentStill ? nil : .easeOut(duration: 0.16) }
    static var contentSpring: Animation? { contentStill ? nil : .spring(response: 0.3, dampingFraction: 0.82) }
    static var contentSmooth: Animation? { contentStill ? nil : .smooth(duration: 0.28) }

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

extension AnyTransition {
    /// A section opening under its heading: it fades in while easing down a little. (Moved in by its whole height, it
    /// slid across the heading and whatever was above.)
    static var unfold: AnyTransition { .opacity.combined(with: .offset(y: -8)) }
}

extension View {
    /// A symbol that turns into another where it is as `value` changes (Copy, then a tick). At once with Reduce Motion.
    func symbolSwaps<V: Equatable>(on value: V) -> some View {
        contentTransition(Motion.contentStill ? .identity : .symbolEffect(.replace)).animation(Motion.contentSmooth, value: value)
    }

    /// A switch that's on is the system's green, as on iPhone (the controls' graphite looked too much like off), unless
    /// Ufolio follows the Mac's accent colour. Kept in Core, so Force Field's card can use it too.
    func switchTint() -> some View { modifier(SwitchTint()) }
}

/// Watches the setting, so switches on screen change the moment it does.
private struct SwitchTint: ViewModifier {
    @AppStorage(Prefs.useMacAccent) private var useMac = false
    func body(content: Content) -> some View { content.tint(useMac ? Color.accentColor : Color.green) }
}

/// Content's tiles and cards: as `.pop`, and they give a little under the press (they only dim with Reduce Motion).
struct PressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.86 : 1)
            .scaleEffect(configuration.isPressed && !Motion.contentStill ? 0.97 : 1)
            .animation(Motion.contentSpring, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressButtonStyle {
    static var press: PressButtonStyle { PressButtonStyle() }
}

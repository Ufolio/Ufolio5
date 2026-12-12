import AppKit

enum Motion {
    /// Whether to keep things still: the Mac's Reduce Motion, or Ufolio's own (Settings › Accessibility).
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }
}

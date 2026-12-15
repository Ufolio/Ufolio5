import AppKit

/// Settings › Appearance: System, Light or Dark for all of Ufolio, through NSApp.appearance (nil
/// follows the Mac). Windows that set their own look on purpose (the private window and the
/// Setup Guide are always dark) keep it: a window's own appearance wins over the app's.
@MainActor
enum AppAppearance {
    private static var applied: AppearanceChoice?
    private static var watch: NSObjectProtocol?

    /// At launch: applies the choice, then follows it as it changes (in Settings, or from Sync).
    static func start() {
        apply()
        guard watch == nil else { return }
        watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { apply() }
        }
    }

    static func apply() {
        let choice = AppearanceChoice.current()
        guard choice != applied else { return }
        applied = choice
        NSApp.appearance = switch choice {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

import Foundation

/// Settings › Appearance: Ufolio's look. System follows the Mac; Light and Dark keep to one. The
/// private window and the Setup Guide stay dark whatever is chosen.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    /// What VoiceOver says for its card.
    var spoken: String {
        switch self {
        case .system: "System: follows your Mac’s appearance"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    static func current(_ store: UserDefaults = .standard) -> AppearanceChoice {
        AppearanceChoice(rawValue: store.string(forKey: Prefs.appearance) ?? "") ?? .system
    }
}

/// Settings › General › Save downloads to: the Downloads folder, a folder of your own, or a save
/// panel for each download. Kept as one string: "" (Downloads), "ask", or the folder's path.
/// Ufolio isn't sandboxed, so a path is enough (no security-scoped bookmark is needed).
enum DownloadLocation: Equatable {
    case downloads, ask, folder(String)

    init(stored: String) {
        switch stored {
        case "": self = .downloads
        case "ask": self = .ask
        default: self = stored.hasPrefix("/") ? .folder(stored) : .downloads
        }
    }
    var stored: String {
        switch self {
        case .downloads: ""
        case .ask: "ask"
        case .folder(let path): path
        }
    }
}

/// Settings › General › Remove download items: when finished downloads leave the list (the files
/// stay where they are). Manually is how it always was: until you click Clear.
enum DownloadAutoRemove: String, CaseIterable, Identifiable {
    case day, quit, manually
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: "After one day"
        case .quit: "When Ufolio quits"
        case .manually: "Manually"
        }
    }
    static func current(_ store: UserDefaults = .standard) -> DownloadAutoRemove {
        DownloadAutoRemove(rawValue: store.string(forKey: Prefs.removeDownloads) ?? "") ?? .manually
    }
    /// Whether a download that ended at `ended` leaves the list now (After one day only; quitting
    /// is handled as Ufolio quits).
    func isDue(endedAt ended: Date, now: Date) -> Bool {
        // Or "ended" over a day ahead of the clock: finished while the clock was set ahead, it stayed on the list until
        // that date came round (months, perhaps), however long ago it really finished.
        self == .day && (now.timeIntervalSince(ended) >= 86_400 || ended.timeIntervalSince(now) > 86_400)
    }
}

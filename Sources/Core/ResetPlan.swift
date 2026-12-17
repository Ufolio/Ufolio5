import Foundation

/// Settings › Privacy & Security › Reset Ufolio: what goes, worked out without touching anything,
/// so it can be listed in the box and checked by tests. ResetUfolio carries it out.
enum ResetPlan {
    enum Item: String, CaseIterable, Equatable {
        case history, websiteData, settings, session, bookmarks, orbits, extensions, passwords

        /// As the box lists it.
        var label: String {
            switch self {
            case .history: "History"
            case .websiteData: "Website data and cookies"
            case .settings: "Settings"
            case .session: "Open tabs and windows"
            case .bookmarks: "Bookmarks and Save4Later"
            case .orbits: "Orbits"
            case .extensions: "Extensions"
            case .passwords: "Saved passwords and cards"
            }
        }

        /// Its files and folders in Ufolio's own folder, by name: nothing else is ever removed.
        /// (Passwords are emptied inside the vault instead, and website data through WebKit.)
        var files: [String] {
            switch self {
            case .history: ["history.json", "recently-closed.json", "privacy-report.json"]
            case .websiteData: ["SitePermissions.json", "Tile Icons"]
            case .settings: ["Filters", "Profiles", "sync-state.json", "sync-pairing-code"]
            case .session: ["Session.json"]
            // Save4Later's pages too: they outlived a reset, every page you'd kept to read still listed.
            case .bookmarks: ["bookmarks.json", "Save4Later.json", "Save4Later Photos"]
            case .orbits: ["Orbits.json"]
            case .extensions: ["Extensions"]
            case .passwords: []
            }
        }
    }

    /// Everything, and saved passwords and cards only if you ticked the box.
    static func items(includingPasswords: Bool) -> [Item] {
        Item.allCases.filter { $0 != .passwords || includingPasswords }
    }

    /// The box's list: one line per item.
    static func summary(includingPasswords: Bool) -> String {
        items(includingPasswords: includingPasswords).map { "• " + $0.label }.joined(separator: "\n")
    }

    /// The files to remove, as full paths inside `support`. A name that would lead out of it
    /// (a "..", a slash) is never included.
    static func files(for items: [Item], in support: URL) -> [URL] {
        let base = support.standardizedFileURL
        return items.flatMap(\.files).compactMap { name in
            guard !name.isEmpty, !name.contains("/"), !name.contains(".."), name != "." else { return nil }
            let url = base.appendingPathComponent(name).standardizedFileURL
            return url.deletingLastPathComponent().path == base.path ? url : nil
        }
    }

    /// Settings kept through a reset: the update channel and the updater's own state, so a reset
    /// never changes which updates you get or trips the failed-launch check.
    static let keptKeys: Set<String> = [Prefs.betaUpdates, "minimumVersionIssued", "launch.failures", "launch.version"]
    static func keepsSetting(_ key: String) -> Bool {
        // The Vault's wrong-guess count and wait stay, or resetting would undo them.
        keptKeys.contains(key) || key.hasPrefix("updates.") || key.hasPrefix("theVault.")
    }
}

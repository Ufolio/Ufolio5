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
            case .bookmarks: "Bookmarks, Save4Later and Boomerangs"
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
            // The pairing code's last good copy too (SyncLock's "….pairing"): it outlived a reset.
            case .settings: ["Filters", "Profiles", "sync-state.json", "sync-pairing-code", "sync-pairing-code.pairing"]
            case .session: ["Session.json"]
            // Save4Later's pages too: they outlived a reset, every page you'd kept to read still listed.
            case .bookmarks: ["bookmarks.json", "Save4Later.json", "Save4Later Photos", "Boomerang.json"]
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
    /// (a "..", a slash) is never included. `present`: the names in `support`, for the copies of damaged files.
    static func files(for items: [Item], in support: URL, present: [String] = []) -> [URL] {
        let base = support.standardizedFileURL
        let names = items.flatMap(\.files)
        return (names + damagedCopies(of: names, among: present)).compactMap { name in
            guard !name.isEmpty, !name.contains("/"), !name.contains(".."), name != "." else { return nil }
            let url = base.appendingPathComponent(name).standardizedFileURL
            return url.deletingLastPathComponent().path == base.path ? url : nil
        }
    }

    /// The copies kept of a damaged file ("history.damaged-1765432100-1A2B3C4D.json", see AppPaths.read; older ones
    /// have no "-1A2B3C4D"): they hold what the file did, so they go with it. A reset left them, and the history or
    /// bookmarks in them.
    static func damagedCopies(of names: [String], among present: [String]) -> [String] {
        let bases = Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
        return present.filter { name in
            guard name.hasSuffix(".json"), let mark = name.range(of: ".damaged-") else { return false }
            let stamp = name[mark.upperBound...].dropLast(5)
            return bases.contains(String(name[..<mark.lowerBound])) && isDamageStamp(stamp)
        }
    }

    /// "1765432100" or "1765432100-1A2B3C4D": the time, then (since beta 24) a few letters so two copies the same
    /// second don't collide.
    static func isDamageStamp(_ stamp: Substring) -> Bool {
        let parts = stamp.split(separator: "-", omittingEmptySubsequences: false)
        guard let time = parts.first, !time.isEmpty, time.allSatisfy(\.isNumber), parts.count <= 2 else { return false }
        guard parts.count == 2 else { return true }
        return parts[1].count == 8 && parts[1].allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }
    }

    /// Settings kept through a reset: the update channel and the updater's own state, so a reset
    /// never changes which updates you get or trips the failed-launch check.
    /// The floors of Force Field's rules pack and PushQuick too (RemoteRules.floorKey, LivePack.floorKey), as the update floor is: reset, an older signed pack
    /// could be taken back once the saved copy had gone.
    static let keptKeys: Set<String> = [Prefs.betaUpdates, "minimumVersionIssued", "launch.failures", "launch.version",
                                        "forceFieldRulesNewestVersion", "livePackNewestVersion"]
    static func keepsSetting(_ key: String) -> Bool {
        // The Vault's wrong-guess count and wait stay, or resetting would undo them.
        keptKeys.contains(key) || key.hasPrefix("updates.") || key.hasPrefix("theVault.")
    }
}

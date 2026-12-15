import Foundation

/// Settings › Force Field › Your filter lists: when the lists were last brought up to date and how
/// many rules are in force. Worked out from what each list already keeps (its rule count and when it
/// was last downloaded), so it costs a sum over a handful of lists.
struct BlockListSummary: Equatable {
    var activeRules: Int
    var activeLists: Int
    /// The newest download among the lists in use (web lists first: a file's date is when it was imported).
    var lastUpdated: Date?

    init(lists: [FilterList]) {
        // Only the lists in force: one waiting to be converted again isn't loaded (ContentBlocker.identifiers).
        let on = lists.filter { $0.enabled && !$0.isOutdated }
        activeRules = on.reduce(0) { $0 + $1.ruleCount }
        activeLists = on.count
        lastUpdated = on.filter { $0.sourceURL != nil }.map(\.updatedAt).max() ?? on.map(\.updatedAt).max()
    }

    /// "12,345 active rules from 3 lists".
    var rulesLine: String {
        "\(activeRules.formatted()) active \(activeRules == 1 ? "rule" : "rules") from \(activeLists.formatted()) \(activeLists == 1 ? "list" : "lists")"
    }

    /// "Last updated 3 Dec 2026 at 09:41", or nil with no lists.
    func updatedLine(_ format: (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }) -> String? {
        lastUpdated.map { "Last updated \(format($0))" }
    }

    /// The lists Update Now fetches again: web lists in use (not a HaGeZi level you've let go).
    static func refreshable(_ lists: [FilterList]) -> [FilterList] {
        lists.filter { $0.enabled && $0.sourceURL != nil && !(HaGeZi.isManaged($0) && !HaGeZi.isWanted($0.sourceURL)) }
    }
}

extension ContentBlocker {
    /// Update Now: every web list in use is downloaded again, one after another (the same path as
    /// the weekly refresh), and Force Field's rules pack is checked. Returns how many lists.
    @discardableResult
    func updateAllListsNow() -> Int {
        let lists = BlockListSummary.refreshable(self.lists)
        lists.forEach(update)
        RemoteRules.shared.checkForUpdate()
        return lists.count
    }
}

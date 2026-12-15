import Foundation

/// The "site forgotten" notice (see ForgetOnClose): sites cleared close together share one notice,
/// which names a single site and counts several ("3 sites forgotten"), rather than stacking up a
/// notice for each. Kept apart from windows and timers so the grouping can be tested.
struct ForgottenSites {
    /// A clear this soon after the last one joins its notice, which is still on screen (every
    /// notice stays 10 seconds; see Notice.readingTime).
    static let joinWithin: TimeInterval = 10

    private(set) var sites: [String] = []
    private var last: Date?

    /// Adds the sites just cleared, and gives every site the notice should now name, oldest first.
    mutating func add(_ cleared: [String], at now: Date) -> [String] {
        if let last, now.timeIntervalSince(last) > Self.joinWithin { sites = [] }
        for site in cleared where !site.isEmpty && !sites.contains(site) { sites.append(site) }
        last = now
        return sites
    }

    /// The notice was closed: the next clear starts a notice of its own.
    mutating func reset() {
        sites = []
        last = nil
    }
}

extension Prefs {
    /// The notice when a closed site's cookies and website data are cleared. On unless turned off.
    static let siteForgottenNotices = "siteForgottenNotices"
    static var siteForgottenNoticesOn: Bool { UserDefaults.standard.object(forKey: siteForgottenNotices) as? Bool ?? true }
}

extension Notice {
    /// One id for every forgotten-sites notice, so a newer one updates the card on screen.
    static let forgottenID = "siteForgotten"

    /// "example.com forgotten", or "3 sites forgotten" for several cleared together.
    static func sitesForgotten(_ sites: [String]) -> Notice {
        let one = sites.count == 1 ? sites[0] : nil
        return Notice(id: forgottenID, kind: .siteForgotten(count: sites.count),
                      title: one.map { Live.text("notice.forgotten.title", "\($0) forgotten", ["site": $0]) }
                          ?? Live.text("notice.forgotten.titleMany", "\(sites.count) sites forgotten", ["count": "\(sites.count)"]),
                      detail: one != nil
                          ? Live.text("notice.forgotten.detail", "Its cookies and website data were cleared after you closed it.")
                          : Live.text("notice.forgotten.detailMany", "Their cookies and website data were cleared after you closed them."))
    }
}

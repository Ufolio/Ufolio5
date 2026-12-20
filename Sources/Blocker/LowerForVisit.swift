import AppKit
import SwiftUI

/// "Lower for this visit": Force Field off in one tab, for the site it's on, until the tab goes
/// to another site (or you raise it again). The site's own switch is for good; this is for the
/// one time a page needs everything let through, without changing anything for next time.
/// Kept by each window for its tabs, keyed by tab.
struct VisitLowering<Key: Hashable> {
    /// Each lowered tab, with the site it was lowered on.
    private(set) var sites: [Key: String] = [:]

    func isLowered(_ key: Key) -> Bool { sites[key] != nil }

    mutating func lower(_ key: Key, on host: String) { sites[key] = Domains.site(host) }

    mutating func raise(_ key: Key) { sites[key] = nil }

    /// The tab is going to `host`: off that site, Force Field comes back on. Returns true if it
    /// was raised (so the tab's rules need setting up again).
    @discardableResult
    mutating func navigated(_ key: Key, to host: String?) -> Bool {
        guard let site = sites[key] else { return false }
        // A page with no host (about:blank while a new page starts, say) isn't leaving the site.
        guard let host, !host.isEmpty, Domains.site(host) != site else { return false }
        sites[key] = nil
        return true
    }
}

/// What the panel needs for the visit's own controls, filled in by the window.
struct VisitControls {
    /// Force Field is lowered in this tab until it leaves the site.
    var lowered = false
    /// Lowers (true) or raises (false) Force Field in this tab, then loads the page again.
    var setLowered: (Bool) -> Void = { _ in }
    /// Raises it without loading the page again, for a change that loads it anyway.
    var dropLowered: () -> Void = {}
    /// The page shown, for Report a Broken Site (only its scheme and host are ever sent).
    var pageURL: URL?
}

extension ForceFieldPanel {
    /// The panel with the visit's own controls (lowering, the page's blocked companies, reporting).
    func visiting(_ controls: VisitControls) -> ForceFieldPanel {
        var panel = self
        panel.visit = controls
        return panel
    }
}
